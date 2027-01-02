import Foundation
import Libbox
import NetworkExtension
import os
#if os(iOS)
    import FileProvider
#endif

private let logger = Logger(category: "ExtensionProfile")

@MainActor
public class ExtensionProfile: ObservableObject {
    public static let controlKind = AppConfiguration.widgetControlKind

    private let manager: NEVPNManager?
    private var connection: NEVPNConnection?
    private var observer: Any?
    private let isMock: Bool

    @Published public var status: NEVPNStatus
    @Published public var connectedDate: Date?

    /// VPN4TV: the connection's status and start as the system has them now.
    /// The published ones follow only once register() observes them, which
    /// Siri and the Shortcuts app (IntentsExtension) never do.
    public var liveStatus: NEVPNStatus {
        manager?.connection.status ?? status
    }

    public var liveConnectedDate: Date? {
        manager.map { $0.connection.connectedDate } ?? connectedDate
    }
    /// VPN4TV: a start from the app is preparing its options (subscription
    /// refresh, DNS probe, server names), before the system reports anything.
    @Published public private(set) var isPreparing = false

    public init(_ manager: NEVPNManager) {
        self.manager = manager
        connection = manager.connection
        status = manager.connection.status
        connectedDate = manager.connection.connectedDate
        isMock = false
    }

    private init(mockStatus: NEVPNStatus, mockConnectedDate: Date?) {
        manager = nil
        connection = nil
        status = mockStatus
        connectedDate = mockConnectedDate
        isMock = true
    }

    private static var _mock: ExtensionProfile?

    public static var mock: ExtensionProfile {
        if _mock == nil {
            var connected = true
            #if DEBUG
                // VPN4TV: pictures of Home without a connection (showSample).
                connected = !["ended", "starting"].contains(UserDefaults.standard.string(forKey: "vpn4tv.shot") ?? "")
            #endif
            _mock = ExtensionProfile(mockStatus: connected ? .connected : .disconnected, mockConnectedDate: connected ? Date().addingTimeInterval(-3600) : nil)
        }
        return _mock!
    }

    /// VPN4TV (iPhone, iPad): no manager and no connection: Home before the
    /// VPN configuration exists.
    private init(unconfigured _: Void) {
        manager = nil
        connection = nil
        status = .disconnected
        connectedDate = nil
        isMock = false
    }

    private static var _unconfigured: ExtensionProfile?

    /// VPN4TV (iPhone, iPad): what Home stands on before the VPN configuration
    /// exists (DashboardView): the configuration is added at the first
    /// Connect, from Home (VPN4TVAllowVPNView), no longer before Home. Its
    /// status stays «disconnected» and start() and stop() do nothing: Home
    /// sends a Connect to the permission screen instead, and ExtensionEnvironments
    /// keeps extensionProfile nil until the configuration is there.
    public static var unconfigured: ExtensionProfile {
        if let profile = _unconfigured {
            return profile
        }
        let profile = ExtensionProfile(unconfigured: ())
        _unconfigured = profile
        return profile
    }

    public func register() {
        guard !isMock, let manager else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSNotification.Name.NEVPNStatusDidChange,
            object: manager.connection,
            queue: nil
        ) { [weak self] notification in
            guard let connection = notification.object as? NEVPNConnection else {
                return
            }
            Task { @MainActor in
                guard let self else {
                    return
                }
                self.connection = connection
                self.status = connection.status
                self.connectedDate = connection.connectedDate
                if connection.status == .disconnected {
                    Self.schedulePromoteOOMDraft()
                }
                #if os(iOS)
                    if #available(iOS 16.0, *) {
                        if connection.status == .connected || connection.status == .disconnected {
                            Self.signalFileProviderChanges()
                        }
                    }
                #endif
            }
        }
    }

    private static func schedulePromoteOOMDraft() {
        Task.detached {
            try? await Task.sleep(nanoseconds: 2 * NSEC_PER_SEC)
            #if os(macOS)
                if Variant.useSystemExtension {
                    guard HelperServiceManager.rootHelperStatus == .enabled else {
                        return
                    }
                    do {
                        try RootHelperClient.shared.promoteOOMDraft()
                    } catch {
                        logger.warning("promote OOM draft: \(error.localizedDescription)")
                    }
                    return
                }
            #endif
            LibboxPromoteOOMDraft()
        }
    }

    #if os(iOS)
        @available(iOS 16.0, *)
        private static func signalFileProviderChanges() {
            Task.detached {
                guard let domain = try? await NSFileProviderManager.domains()
                    .first(where: { $0.identifier.rawValue == AppConfiguration.fileProviderDomainID }),
                    let manager = NSFileProviderManager(for: domain)
                else {
                    return
                }
                try? await manager.signalEnumerator(for: .workingSet)
            }
        }
    #endif

    nonisolated deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private static func makeDefaultOnDemandRules() -> [NEOnDemandRule] {
        let rule = NEOnDemandRuleConnect()
        rule.interfaceTypeMatch = .any
        rule.probeURL = URL(string: "http://captive.apple.com")
        return [rule]
    }

    private func setOnDemandRules(useDefaultRules: Bool) async {
        guard let manager else { return }
        if useDefaultRules {
            manager.onDemandRules = Self.makeDefaultOnDemandRules()
        } else {
            let rules = await SharedPreferences.onDemandRules.get()
            manager.onDemandRules = rules.isEmpty ? Self.makeDefaultOnDemandRules() : rules.map { $0.toNERule() }
        }
    }

    public func updateOnDemand(enabled: Bool, useDefaultRules: Bool) async throws {
        guard let manager else { return }
        // VPN4TV: armed on-demand starts the tunnel from the saved start options:
        // bring them up to date first.
        if enabled, !status.isConnected {
            await refreshStartOptionsSnapshot()
        }
        await loadManager()
        manager.isOnDemandEnabled = enabled
        if !enabled {
            if let proto = manager.protocolConfiguration as? NETunnelProviderProtocol {
                var config = proto.providerConfiguration ?? [:]
                if config.removeValue(forKey: "wasOnDemandEnabled") != nil {
                    proto.providerConfiguration = config
                }
            }
        }
        await setOnDemandRules(useDefaultRules: useDefaultRules)
        try await manager.saveToPreferences()
    }

    @available(iOS 16.0, macOS 13.0, tvOS 17.0, *)
    public func fetchLastDisconnectError() async throws {
        guard let connection else { return }
        try await connection.fetchLastDisconnectError()
    }

    /// VPN4TV: which start is the current one: a cancelled one ends at its next step and must not touch the one after it.
    private var startNumber = 0
    /// VPN4TV: somebody has disconnected, here or with the app's other buttons: a connection that ends without that has ended by itself.
    private var stopAsked = false

    /// VPN4TV: the app has seen the connection end, and nobody here asked for it: for the Mac's system extension, which cannot
    /// leave a note (EndNotice). The system keeps an error for what it gave up itself, and none for a switch a person turned.
    public func endedByItself() async -> Bool {
        guard Variant.useSystemExtension, !stopAsked, status == .disconnected, manager?.isOnDemandEnabled != true, let connection else { return false }
        if #available(iOS 16.0, macOS 13.0, tvOS 17.0, *) {
            do { try await connection.fetchLastDisconnectError() } catch { return (error as NSError).domain == NEVPNConnectionErrorDomain }
        }
        return false
    }

    /// VPN4TV: Cancel, pressed while the app prepares a start or the system brings the tunnel up: with a bad network that takes most of a minute.
    public func cancelStart() async throws {
        startNumber += 1
        isPreparing = false
        if status != .disconnected { try await stop() }
    }

    public func start() async throws {
        if isMock {
            status = .connecting
            try await Task.sleep(nanoseconds: 500_000_000)
            status = .connected
            connectedDate = Date()
            return
        }
        guard let manager else { return }
        // VPN4TV: one start at a time: a second press while this one prepares
        // would run the whole preparation again in parallel.
        guard !isPreparing else { return }
        isPreparing = true
        stopAsked = false
        startNumber += 1
        let number = startNumber
        defer { if number == startNumber { isPreparing = false } }
        func goOn() throws { if number != startNumber { throw CancellationError() } }
        #if os(macOS)
            // VPN4TV: not in the system extension of an earlier build, which is
            // being replaced after an update.
            if Variant.useSystemExtension, let replacement = SystemExtension.replacement {
                _ = await Self.valueWithin(Self.replacementWait, of: replacement)
            }
        #endif
        // VPN4TV: a start the user asks for (Home, Shortcuts, the widget, a
        // restart) tries FakeDNS and dns-ru on this network again: the
        // self-checks' fallbacks hold for one session. Before the options are
        // built from them. The self-checks themselves apply theirs by a reload.
        await SharedPreferences.fakeDnsAutoDisabled.set(false)
        await SharedPreferences.ruDirectDnsFallback.set(false)
        try await fetchProfile()
        // VPN4TV: the options first, saved where starts by the system read them,
        // and only then the configuration with on-demand armed: once it is saved
        // the system may start the tunnel by itself, from those saved options.
        try goOn()
        let options = try await prepareStartOptions(.start)
        try goOn()
        Self.writeStartOptionsSnapshot(options)
        await loadManager()
        try goOn()
        manager.isEnabled = true
        let alwaysOn = await SharedPreferences.alwaysOn.get()
        let onDemandEnabled = await SharedPreferences.onDemandEnabled.get()
        if alwaysOn || onDemandEnabled {
            manager.isOnDemandEnabled = true
            await setOnDemandRules(useDefaultRules: alwaysOn)
        }
        if let proto = manager.protocolConfiguration as? NETunnelProviderProtocol {
            var config = proto.providerConfiguration ?? [:]
            if config.removeValue(forKey: "wasOnDemandEnabled") != nil {
                proto.providerConfiguration = config
            }
            // VPN4TV: a configuration an earlier build installed shows sing-box
            // as its server in Settings > VPN; VPN4TV from this save on.
            if proto.serverAddress != Variant.applicationName {
                proto.serverAddress = Variant.applicationName
            }
        }
        if manager.localizedDescription != Variant.applicationName {
            manager.localizedDescription = Variant.applicationName
        }
        #if !os(tvOS)
            if let protocolConfiguration = manager.protocolConfiguration {
                await Self.applyTunnelSettings(to: protocolConfiguration)
            }
        #endif
        try await manager.saveToPreferences()
        if number != startNumber {
            // Saved a moment too late: with on-demand armed the system would start it all the same.
            try? await stop()
            throw CancellationError()
        }
        do {
            try manager.connection.startVPNTunnel(options: options)
        } catch {
            // VPN4TV: with on-demand armed the save may already have started it
            // (from the options saved above).
            let current = manager.connection.status
            if current == .connecting || current == .connected {
                logger.info("startVPNTunnel: already \(current == .connected ? "connected" : "connecting"): \(error.localizedDescription)")
                return
            }
            throw error
        }
    }

    #if !os(tvOS)
        /// VPN4TV: the switches of Settings › Tunnel, NEVPNProtocol's own flags,
        /// onto the configuration's protocol (start, saveTunnelSettings).
        private static func applyTunnelSettings(to protocolConfiguration: NEVPNProtocol) async {
            protocolConfiguration.includeAllNetworks = await SharedPreferences.includeAllNetworks.get()
            protocolConfiguration.excludeLocalNetworks = await SharedPreferences.excludeLocalNetworks.get()
            protocolConfiguration.enforceRoutes = await SharedPreferences.enforceRoutes.get()
            if #available(iOS 16.4, macOS 13.3, *) {
                protocolConfiguration.excludeAPNs = await SharedPreferences.excludeAPNs.get()
                protocolConfiguration.excludeCellularServices = await SharedPreferences.excludeCellularServices.get()
            }
            if #available(iOS 17.4, macOS 14.4, *) {
                protocolConfiguration.excludeDeviceCommunication = await SharedPreferences.excludeDeviceCommunication.get()
            }
        }

        /// VPN4TV: a Tunnel switch changed while the tunnel is down. A start by
        /// the system (Control Center, on-demand, Shortcuts) runs the saved
        /// configuration, whose flags the extension follows (includeAllNetworks
        /// for the core too, ExtensionProvider.sessionIncludeAllNetworks), with
        /// the saved start options, and only a start from the app wrote the
        /// switches there: both get them now. The options first, as in start():
        /// once the configuration is saved the system may start the tunnel by
        /// itself, from them. Only for a configuration in place and stopped:
        /// one the user removed in Settings › VPN (invalid) is not saved back,
        /// which would install it again behind the system's question; whether
        /// it is the enabled one and its on-demand stay as they are.
        public func saveTunnelSettings() async throws {
            guard !isMock, let manager else { return }
            await refreshStartOptionsSnapshot()
            await loadManager()
            guard manager.connection.status == .disconnected, let protocolConfiguration = manager.protocolConfiguration else {
                return
            }
            await Self.applyTunnelSettings(to: protocolConfiguration)
            try await manager.saveToPreferences()
        }
    #endif

    public func reloadService() async throws {
        if isMock {
            return
        }
        let options = try await prepareStartOptions(.reload)
        let data = try ExtensionStartOptions.encode(options)
        guard let session = connection as? NETunnelProviderSession else {
            throw NSError(domain: "ExtensionStartOptions", code: -1, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "The VPN session is unavailable."),
            ])
        }
        // VPN4TV: the extension answers within its watchdog (LifecycleWatchdog,
        // 45 s and the hang report); past that the reload is not waited for.
        let gate = ResumeGate()
        let response: Data? = try await withCheckedThrowingContinuation { continuation in
            let timeout = DispatchWorkItem {
                guard gate.open() else { return }
                continuation.resume(throwing: NSError(domain: "ExtensionStartOptions", code: -1, userInfo: [
                    NSLocalizedDescriptionKey: String(format: String(localized: "The VPN did not answer the reload within %lld s."), Int(Self.reloadAnswerWait)),
                ]))
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + Self.reloadAnswerWait, execute: timeout)
            do {
                try session.sendProviderMessage(data) { response in
                    timeout.cancel()
                    if gate.open() { continuation.resume(returning: response) }
                }
            } catch {
                timeout.cancel()
                if gate.open() { continuation.resume(throwing: error) }
            }
        }
        if let response, !response.isEmpty {
            let message = String(data: response, encoding: .utf8) ?? "Unknown error"
            throw NSError(domain: "ExtensionStartOptions", code: -1, userInfo: [
                NSLocalizedDescriptionKey: message,
            ])
        }
    }

    /// VPN4TV: the running extension's lines for Send to support
    /// (SupportState): xray's warnings and errors and a check of the bridges'
    /// ports. Empty when the extension does not run or does not answer within
    /// SupportState.answerWait.
    public func supportState() async -> [String] {
        SupportState.decode(await ask(SupportState.request, wait: SupportState.answerWait))
    }

    /// VPN4TV: a question of the app to the running extension and its answer:
    /// SupportState, PastTunnel, RussiaDirectRuntime.stateRequest. Nil when
    /// the extension does not run or does not answer within `wait`.
    public func ask(_ message: Data, wait: TimeInterval) async -> Data? {
        guard !isMock, let session = connection as? NETunnelProviderSession else { return nil }
        let gate = ResumeGate()
        return await withCheckedContinuation { continuation in
            let timeout = DispatchWorkItem {
                if gate.open() { continuation.resume(returning: nil) }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + wait, execute: timeout)
            do {
                try session.sendProviderMessage(message) { response in
                    timeout.cancel()
                    if gate.open() { continuation.resume(returning: response) }
                }
            } catch {
                timeout.cancel()
                if gate.open() { continuation.resume(returning: nil) }
            }
        }
    }

    /// VPN4TV: how much network building the start options may cost.
    private enum PrepareMode {
        /// A start from the app: an expired subscription is refreshed, the DNS
        /// probe redone when its cached result is old, server names resolved;
        /// each within a few seconds.
        case start
        /// A reload of the running tunnel. The app's own traffic goes through it,
        /// so no probe (the cached one, made off the tunnel) and no subscription
        /// refresh (its callers have just updated, or changed a setting); only
        /// server names without a fresh answer in the cache are resolved.
        case reload
        /// The saved start options for starts by the system: nothing from the
        /// network, only what is cached.
        case snapshot
    }

    /// VPN4TV: what an expired subscription's refresh may hold up a start for;
    /// past that the start goes on with the stored config and the refresh ends
    /// in the background. An empty config has nothing to start with: it waits
    /// longer.
    private static let refreshWaitExpired: TimeInterval = 3
    private static let refreshWaitEmpty: TimeInterval = 15
    /// VPN4TV: the budget for resolving the server names, run alongside the DNS
    /// probe (which gives up on a candidate after 3 s).
    private static let resolveBudget: TimeInterval = 4
    #if os(macOS)
        /// VPN4TV: what the replacement of the system extension may hold up a start for.
        private static let replacementWait: TimeInterval = 20
    #endif
    /// VPN4TV: how long a reload's answer from the extension is waited for.
    private static let reloadAnswerWait: TimeInterval = 60

    private func prepareStartOptions(_ mode: PrepareMode) async throws -> [String: NSObject] {
        var options: [String: NSObject] = [
            "manualStart": NSNumber(value: true),
            "locale": NSString(string: ApplicationLocale.preferredIdentifier),
        ]

        let profileID = await SharedPreferences.selectedProfileID.get()
        guard let profile = try await ProfileManager.get(profileID) else {
            throw NSError(domain: "ExtensionProfile", code: -1, userInfo: [
                // VPN4TV: in the user's language, as Android's "Подписка не настроена".
                NSLocalizedDescriptionKey: String(localized: "No key added."),
            ])
        }

        // VPN4TV: if the persisted subscription is expired (or the config file is
        // empty), refresh via the converter before starting — avoids repeatedly
        // connecting to a dead/absent config. Best-effort: keep the old config on
        // failure so an offline start still uses what we have. Bounded: see
        // refreshWaitExpired.
        if mode == .start, profile.type == .remote, let id = profile.id {
            let emptyConfig = ((try? await profile.readAsync())?.isEmpty ?? true)
            let expired = await SubscriptionInfo.load(profileID: id)?.isExpired ?? false
            if emptyConfig || expired {
                await Self.refreshSubscription(profile, wait: emptyConfig ? Self.refreshWaitEmpty : Self.refreshWaitExpired)
            }
        }

        var configContent = try await profile.readAsync()
        // VPN4TV: DNS-resilience transforms, applied app-side (network exists
        // before the tunnel). Probe the reachable DoH/UDP resolver, rewrite
        // dns-remote/dns-direct, and pin outbound server hostnames via the DoH
        // chain (sing-box has no DNS-server failover). Best-effort: any failure
        // leaves the config unchanged. The probe and the names run side by side,
        // each bounded, and both keep what they found in the app group.
        let hosts = ConfigTransforms.serverHosts(configContent)
        let preferred = await DnsProber.cached()?.passed ?? []
        async let probedDns: DnsProber.DnsResult? = mode == .start ? DnsProber.forStart() : DnsProber.cached()
        async let pinned = DoHResolver.preResolve(hosts, budget: Self.resolveBudget, network: mode != .snapshot, preferred: preferred)
        configContent = await ConfigTransforms.injectProbedDns(configContent, probedDns)
        configContent = await ConfigTransforms.injectResolvedHosts(configContent, pinned)
        // VPN4TV: the cache file, where the core remembers the chosen server,
        // also in configs saved before the generator always wrote it.
        configContent = ConfigTransforms.ensureCacheFile(configContent)
        // VPN4TV: the log level of this build (warn in release, LogPrivacy),
        // also in configs saved with info before.
        configContent = LogPrivacy.applyCoreLevel(configContent)
        // VPN4TV: and without the pinned mixed stack, which includeAllNetworks refuses.
        configContent = ConfigTransforms.dropMixedStack(configContent)
        // VPN4TV: strip FakeDNS when the user disabled it or the post-connect
        // health self-heal flagged the fakeip path as broken on this network.
        let fakeDnsEnabled = await SharedPreferences.fakeDnsEnabled.get()
        let fakeDnsAutoDisabled = await SharedPreferences.fakeDnsAutoDisabled.get()
        if !fakeDnsEnabled || fakeDnsAutoDisabled {
            configContent = ConfigTransforms.stripFakeDns(configContent)
        }
        // VPN4TV: LAN destinations go direct unless the user turned it off.
        if await SharedPreferences.bypassLan.get() {
            configContent = ConfigTransforms.injectBypassLanRule(configContent)
        }
        #if os(macOS)
            // VPN4TV: chosen programs past the VPN, or only they through it.
            configContent = await PerApp.apply(configContent, mode: PerApp.Mode(rawValue: SharedPreferences.perAppMode.get()) ?? .off, bundles: SharedPreferences.perAppBundles.get())
        #endif
        // VPN4TV: the device sets its clock past the tunnel.
        configContent = ConfigTransforms.timePastTunnel(configContent)
        options["configContent"] = NSString(string: configContent)
        // VPN4TV: Russia direct goes into the config in the extension, at every
        // start and reload (RussiaDirectRuntime), so a start from the system's
        // snapshot of these options gets it too; here only what decides it.
        let ruDirect: String
        if await SharedPreferences.allThroughVpn.get() {
            ruDirect = "user"
        } else if let id = profile.id, await SubscriptionInfo.ruDirectOff(profileID: id) {
            ruDirect = "head"
        } else {
            ruDirect = "on"
        }
        options[RussiaDirectRuntime.optionState] = NSString(string: ruDirect)
        if let id = profile.id {
            let extra = await SubscriptionInfo.ruVpnExtra(profileID: id)
            options[RussiaDirectRuntime.optionExtra] = NSString(string: extra.joined(separator: ","))
        }
        options[RussiaDirectRuntime.optionDnsFallback] = await NSNumber(value: SharedPreferences.ruDirectDnsFallback.get())

        // VPN4TV: pass bridge sidecar configs (xray/outline/wireproxy) written
        // next to the profile config to the NE, which starts the embedded bridges.
        let baseDir: URL = profile.type == .icloud ? FilePath.iCloudDirectory : FilePath.sharedDirectory
        let configFile = baseDir.appendingPathComponent(profile.path).path
        let sidecars = ConfigGenerator.readSidecars(configPath: configFile)
        if let x = sidecars.xray { options[BridgeOrchestrator.optionXray] = NSString(string: x) }
        if let o = sidecars.outline { options[BridgeOrchestrator.optionOutline] = NSString(string: o) }
        if let w = sidecars.wireproxy { options[BridgeOrchestrator.optionWireproxy] = NSString(string: w) }
        if let o = sidecars.olcrtc { options[BridgeOrchestrator.optionOlcrtc] = NSString(string: o) }
        if let t = sidecars.tt { options[BridgeOrchestrator.optionTrustTunnel] = NSString(string: t) }

        #if os(macOS)
            options["oomKillerEnabled"] = await NSNumber(value: SharedPreferences.oomKillerEnabled.get())
            options["oomMemoryLimitMB"] = await NSNumber(value: SharedPreferences.oomMemoryLimitMB.get())
            options["oomKillerKillConnections"] = await NSNumber(value: SharedPreferences.oomKillerKillConnections.get())
        #endif
        let alwaysOn = await SharedPreferences.alwaysOn.get(), byRules = await SharedPreferences.onDemandEnabled.get()
        options[EndNotice.optionOnDemand] = NSNumber(value: alwaysOn || byRules)
        options[ReportUploader.automaticUploadsOption] = NSNumber(value: ReportUploader.automaticUploadsEnabled)
        options["systemProxyEnabled"] = await NSNumber(value: SharedPreferences.systemProxyEnabled.get())
        options["autoRouteUseSubRangesByDefault"] = await NSNumber(value: SharedPreferences.autoRouteUseSubRangesByDefault.get())
        options["excludeAPNsRoute"] = await NSNumber(value: SharedPreferences.excludeAPNsRoute.get())

        #if !os(tvOS)
            options["includeAllNetworks"] = await NSNumber(value: SharedPreferences.includeAllNetworks.get())
        #endif

        #if os(tvOS)
            options["commandServerPort"] = await NSNumber(value: SharedPreferences.commandServerPort.get())
            options["commandServerSecret"] = await NSString(string: SharedPreferences.commandServerSecret.get())
        #endif

        return options
    }

    /// VPN4TV: refresh an expired subscription before a start, waiting for it
    /// at most `wait` seconds. One that ends later applies itself as any update
    /// does (onProfileUpdated: a reload, or the saved start options).
    private static func refreshSubscription(_ profile: Profile, wait: TimeInterval) async {
        let refresh = Task.detached { () -> Bool in
            (try? await SubscriptionUpdater.update(profile).changed) ?? false
        }
        if await valueWithin(wait, of: refresh) != nil {
            return
        }
        logger.info("subscription refresh still running after \(Int(wait)) s, starting with the stored config")
        Task.detached {
            if await refresh.value {
                try? await profile.onProfileUpdated()
            }
        }
    }

    /// VPN4TV: the value of `task` if it ends within `seconds`, else nil; the
    /// task itself runs on.
    private nonisolated static func valueWithin<T>(_ seconds: TimeInterval, of task: Task<T, Never>) async -> T? {
        let gate = ResumeGate()
        return await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            let timer = Task.detached {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                if !Task.isCancelled, gate.open() { continuation.resume(returning: nil) }
            }
            Task.detached {
                let value = await task.value
                if gate.open() { continuation.resume(returning: value) }
                timer.cancel()
            }
        }
    }

    private final class ResumeGate: @unchecked Sendable {
        private let lock = NSLock()
        private var opened = false

        func open() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if opened { return false }
            opened = true
            return true
        }
    }

    // MARK: - VPN4TV: saved start options

    /// VPN4TV: starts by the system (Control Center, the VPN switch in
    /// Settings, on-demand, the widget) carry no options; the extension then
    /// replays start_options.plist (ExtensionProvider.resolveStartOptions),
    /// which it writes itself only at a start or reload from the app. The app
    /// rewrites it whenever what goes into it changes, so such a start runs the
    /// current profile and settings.
    private nonisolated static func writeStartOptionsSnapshot(_ options: [String: NSObject]) {
        #if os(macOS)
            // The system extension keeps its copy in its own home directory.
            if Variant.useSystemExtension { return }
        #endif
        guard (options["configContent"] as? String)?.isEmpty == false else { return }
        let url = FilePath.sharedDirectory.appendingPathComponent(ExtensionStartOptions.snapshotFileName)
        do {
            try ExtensionStartOptions.encode(options).write(to: url, options: .atomic)
        } catch {
            logger.warning("write start options: \(error.localizedDescription)")
        }
    }

    /// VPN4TV: the last profile was deleted: a start by the system has nothing
    /// to run, and must not bring the deleted keys back from the saved options.
    public nonisolated static func dropStartOptionsSnapshot() {
        #if os(macOS)
            if Variant.useSystemExtension { return }
        #endif
        let url = FilePath.sharedDirectory.appendingPathComponent(ExtensionStartOptions.snapshotFileName)
        try? FileManager.default.removeItem(at: url)
    }

    /// VPN4TV: rebuild the saved start options from the selected profile and
    /// the current settings, with nothing from the network (the cached DNS probe
    /// and server names). For a setting that applies at the next start.
    public func refreshStartOptionsSnapshot() async {
        guard !isMock, manager != nil else { return }
        do {
            let options = try await prepareStartOptions(.snapshot)
            Self.writeStartOptionsSnapshot(options)
        } catch {
            logger.debug("start options snapshot: \(error.localizedDescription)")
        }
    }

    /// VPN4TV: the selected profile, its config or a setting that goes into
    /// the start options changed: a connected tunnel reloads with it at once,
    /// otherwise the saved start options are rewritten for the next start.
    public func applyProfileChange() async throws {
        if status.isConnectedStrict {
            try await reloadService()
        } else {
            await refreshStartOptionsSnapshot()
        }
    }

    /// VPN4TV: Control Center, the widget and Shortcuts save the same
    /// configuration from other processes; saving the copy loaded at launch
    /// after that fails (configurationStale). Load it again before each save.
    private func loadManager() async {
        guard let manager else { return }
        do {
            try await manager.loadFromPreferences()
        } catch {
            logger.warning("load VPN configuration: \(error.localizedDescription)")
            return
        }
        if let observer, manager.connection !== connection {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
            register()
        }
        connection = manager.connection
        status = manager.connection.status
    }

    public func fetchProfile() async throws {
        let profileID = await SharedPreferences.selectedProfileID.get()
        if let profile = try await ProfileManager.get(profileID), profile.type == .icloud {
            _ = try await profile.readAsync()
        }
    }

    public func stop() async throws {
        if isMock {
            status = .disconnecting
            try await Task.sleep(nanoseconds: 300_000_000)
            status = .disconnected
            connectedDate = nil
            return
        }
        guard let manager else { return }
        stopAsked = true
        await loadManager()
        if manager.isOnDemandEnabled {
            if let proto = manager.protocolConfiguration as? NETunnelProviderProtocol {
                var config = proto.providerConfiguration ?? [:]
                config["wasOnDemandEnabled"] = true
                proto.providerConfiguration = config
            }
            manager.isOnDemandEnabled = false
            // VPN4TV: a failed save must not keep the tunnel up: stop it anyway.
            do {
                try await manager.saveToPreferences()
            } catch {
                logger.warning("disable on-demand: \(error.localizedDescription)")
            }
        }
        // VPN4TV: closing the service over the command server first is a
        // courtesy, not a condition: while a start hangs it does not answer, and
        // the stop must still reach the system. The extension's stopTunnel
        // closes the service anyway.
        let close = Task.detached(priority: .userInitiated) {
            do {
                try LibboxNewStandaloneCommandClient()!.serviceClose()
            } catch {
                logger.debug("serviceClose error: \(error.localizedDescription)")
            }
        }
        _ = await Self.valueWithin(1, of: close)
        manager.connection.stopVPNTunnel()
    }

    public func restart() async throws {
        try await stop()
        // VPN4TV: the live status of the connection stop() has just stopped
        // (the manager's, reloaded by loadManager), not the published one:
        // only register()'s observer updates that, and Shortcuts
        // (IntentsExtension) never registers, so there it kept the status from
        // before the stop, and a start or restart from a shortcut stopped the
        // VPN and then gave up. A mock has no manager: its own status. Waited
        // for as long as the extension's stop may take (a start or reload
        // under way holds it up to its stopWait, then the core and the bridges
        // close), and looked at once more after the last wait before giving up:
        // a restart that gives up leaves the VPN off.
        let deadline = ProcessInfo.processInfo.systemUptime + ExtensionProvider.stopDuration
        while (manager?.connection.status ?? status) != .disconnected {
            if ProcessInfo.processInfo.systemUptime >= deadline {
                throw NSError(domain: "ExtensionProfile", code: 0, userInfo: [NSLocalizedDescriptionKey: String(localized: "The VPN didn't stop in time, so the restart was canceled.")])
            }
            try await Task.sleep(nanoseconds: 500 * NSEC_PER_MSEC)
        }
        try await start()
    }

    /// VPN4TV: only what our own app saved may be dropped. A signed app is
    /// given nothing else, but a build without our signature on a Mac got the
    /// settings of every VPN there is, and tried to remove them (macOS refused,
    /// 2027-01-01).
    nonisolated static func isOwn(_ providerID: String, package: String = AppConfiguration.packageName) -> Bool {
        providerID.lowercased().hasPrefix(package.lowercased() + ".")
    }

    public static func load() async throws -> ExtensionProfile? {
        let managers = try await NETunnelProviderManager.loadAllFromPreferences()
        if managers.isEmpty {
            return nil
        }
        // VPN4TV self-heal: an earlier build saved the wrong
        // providerBundleIdentifier (lowercase ".extension"). Such a manager
        // starts with "the VPN app that uses the VPN configuration is not
        // installed". Drop any manager whose provider doesn't match the current
        // appex so the app reinstalls a valid one.
        let expected = Variant.useSystemExtension
            ? AppConfiguration.systemExtensionBundleID
            : AppConfiguration.extensionBundleID
        var valid: [NETunnelProviderManager] = []
        for manager in managers {
            guard let providerID = (manager.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier else { continue }
            if providerID == expected {
                valid.append(manager)
            } else if isOwn(providerID) {
                try? await manager.removeFromPreferences()
            }
        }
        if valid.isEmpty {
            return nil
        }
        let profile = ExtensionProfile(valid[0])
        if profile.status == .disconnected {
            schedulePromoteOOMDraft()
        }
        return profile
    }

    public static func install() async throws {
        let manager = NETunnelProviderManager()
        manager.localizedDescription = Variant.applicationName
        let tunnelProtocol = NETunnelProviderProtocol()
        if Variant.useSystemExtension {
            tunnelProtocol.providerBundleIdentifier = AppConfiguration.systemExtensionBundleID
        } else {
            tunnelProtocol.providerBundleIdentifier = AppConfiguration.extensionBundleID
        }
        // VPN4TV: what Settings > VPN shows as the server.
        tunnelProtocol.serverAddress = Variant.applicationName
        manager.protocolConfiguration = tunnelProtocol
        manager.isEnabled = true
        try await manager.saveToPreferences()
    }
}
