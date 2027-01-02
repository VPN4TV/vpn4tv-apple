import Foundation
import Libbox
import NetworkExtension
import os.log
#if os(iOS)
    import WidgetKit
#endif
#if os(macOS)
    import CoreLocation
#endif

open class ExtensionProvider: NEPacketTunnelProvider {
    private static let logger = Logger(category: "ExtensionProvider")

    public private(set) var commandServer: LibboxCommandServer?
    private lazy var platformInterface = ExtensionPlatformInterface(self)
    /// VPN4TV: the system brings the connection back by itself (EndNotice).
    private var onDemand = false
    private var startOptionsURL: URL?
    private let russiaDirect = RussiaDirectRuntime.shared
    /// VPN4TV: the session marker with the memory figures, and the bridges'
    /// own logs into the core's (SessionMarker, BridgeLogPump).
    private let session = SessionMarker.shared
    /// VPN4TV: the session's warnings and errors on the storage (RunJournal).
    private let journal = RunJournal.shared
    private let bridgeLogs = BridgeLogPump()

    // VPN4TV: what the core's threads read (openTun, includeAllNetworks) while a
    // reload replaces it, the stop flag that a start or reload under way reads,
    // and the reload requests waiting for the gate: under one lock.
    private let stateLock = NSLock()
    private var lockedTunnelOptions: [String: NSObject]?
    private var lockedOverridePreferences: OverridePreferences?
    private var lockedStopping = false
    private var reloadTickets = 0
    private var pendingReload: (ticket: Int, options: [String: NSObject])?
    /// VPN4TV: the fetch of the Outline keys after the start (fetchOutlineKeysAgain).
    private var lockedOutlineAgain: Task<Void, Never>?
    /// VPN4TV: the ports of the bridges the running config dials (BridgeCheck), for Send to support.
    private var lockedBridgePorts: [Int] = []

    public var tunnelOptions: [String: NSObject]? {
        get { locked { lockedTunnelOptions } }
        set { locked { lockedTunnelOptions = newValue } }
    }

    /// VPN4TV: the tunnel is stopping: a start or reload under way gives up at
    /// its next step, and a failed one is not retried or rolled back.
    private var stopping: Bool {
        get { locked { lockedStopping } }
        set { locked { lockedStopping = newValue } }
    }

    // VPN4TV: start, reload and stop run one at a time, in the order they came
    // (Android BoxService: "Starts and reloads run one at a time"). Only the
    // start or reload holding the gate touches the fields below.
    private let lifecycleGate = LifecycleGate()
    /// The watchdog of the start or reload holding the gate.
    private var lifecycle: LifecycleWatchdog?
    /// The options the service last started or reloaded with: a reload that
    /// fails goes back to them.
    private var lastGoodOptions: [String: NSObject]?
    /// VPN4TV: the servers the core refused in the last start or reload, with
    /// its words: it went on without them (OutboundSkip). Each start and reload
    /// tries all the servers anew: a refresh may have mended one.
    private var refusedServers: [String: String] = [:]
    /// VPN4TV: the addresses FakeDNS gave out before stay known (FakeAddresses).
    private let fakeAddresses = FakeAddresses()
    /// The newest reload request a reload has served, and its answer. A burst
    /// of requests is one reload, with the newest options; every request it
    /// served gets its answer.
    private var servedReload: (upTo: Int, answer: Data?) = (0, nil)
    /// VPN4TV: includeAllNetworks for the core, which picks its stack by it:
    /// the flag of the configuration the system started this session with,
    /// which is the one the system enforces. Read at the start and kept for the
    /// session's reloads. The saved start options can lag behind it (a Tunnel
    /// switch saved while the VPN was off, the system extension's own copy of
    /// them), so whatever order the app saves in, the two agree. Nil where a
    /// configuration has no such flag (tvOS): the start option there.
    private var sessionIncludeAllNetworks: Bool?
    /// How long a stop waits for a start or reload under way to let go. One
    /// stuck in the core must not hold the stop; its watchdog deals with it.
    static let stopWait: TimeInterval = 5
    /// VPN4TV: how long a stop waits for the command server to close.
    private static let serverCloseWait: TimeInterval = 1
    /// VPN4TV: the longest a whole stop takes: stopWait, then closing the core
    /// and the bridges, and the system's own delay in reporting the tunnel
    /// down. The app's restart() waits this long for it (ExtensionProfile),
    /// from this one constant, so the two cannot drift apart.
    static let stopDuration: TimeInterval = stopWait + 5

    public struct OverridePreferences {
        public var includeAllNetworks: Bool = false
        public var systemProxyEnabled: Bool = true
        public var autoRouteUseSubRangesByDefault: Bool = false
        public var excludeAPNsRoute: Bool = false
    }

    public var overridePreferences: OverridePreferences? {
        get { locked { lockedOverridePreferences } }
        set { locked { lockedOverridePreferences = newValue } }
    }

    private func locked<T>(_ body: () -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return body()
    }

    private func applyStartOptions(_ options: [String: NSObject]) throws {
        try ApplicationLocale.apply(options["locale"] as? String)
        tunnelOptions = options
        overridePreferences = OverridePreferences(
            includeAllNetworks: sessionIncludeAllNetworks ?? (options["includeAllNetworks"] as? NSNumber)?.boolValue ?? false,
            systemProxyEnabled: (options["systemProxyEnabled"] as? NSNumber)?.boolValue ?? true,
            autoRouteUseSubRangesByDefault: (options["autoRouteUseSubRangesByDefault"] as? NSNumber)?.boolValue ?? false,
            excludeAPNsRoute: (options["excludeAPNsRoute"] as? NSNumber)?.boolValue ?? false
        )
    }

    private func persistStartOptions(_ options: [String: NSObject]) throws {
        guard let startOptionsURL else {
            return
        }
        let data = try ExtensionStartOptions.encode(options)
        try data.write(to: startOptionsURL, options: .atomic)
    }

    private func loadPersistedStartOptions() throws -> [String: NSObject]? {
        guard let startOptionsURL, FileManager.default.fileExists(atPath: startOptionsURL.path) else {
            return nil
        }
        let data = try Data(contentsOf: startOptionsURL)
        return try ExtensionStartOptions.decode(data)
    }

    private func resolveStartOptions(_ startOptions: [String: NSObject]?) throws -> [String: NSObject] {
        if let startOptions, startOptions["configContent"] as? String != nil {
            return startOptions
        }
        let persistedOptions: [String: NSObject]?
        do {
            persistedOptions = try loadPersistedStartOptions()
        } catch {
            throw ExtensionStartupError("(packet-tunnel) error: load start options: \(error.localizedDescription)")
        }
        if let persistedOptions {
            if let startOptions {
                return persistedOptions.merging(startOptions) { _, new in new }
            }
            return persistedOptions
        }
        throw ExtensionStartupError("(packet-tunnel) error: missing start options")
    }

    #if os(macOS)
        private var xpcListener: NSXPCListener!
        private var xpcService: CommandXPCService!
        private var locationManager: CLLocationManager?
        private var locationDelegate: stubLocationDelegate?
    #endif

    override public init() {
        LibboxPrepareCrashSignalHandlers()
        NativeCrashReporter.installForCurrentProcess()
        LibboxReinstallCrashSignalHandlers()
        super.init()
    }

    override open func startTunnel(options startOptions: [String: NSObject]?) async throws {
        // VPN4TV: a new session; a stop of an earlier one no longer counts. The
        // watchdog is armed before anything else and covers the whole start:
        // setup, the command server, the bridges and their Outline keys, Russia
        // direct's check and the core (Android BoxService's connect watchdog).
        stopping = false
        // VPN4TV: this process is past the tunnel already (PastTunnel).
        PastTunnel.inExtension = true
        let watchdog = LifecycleWatchdog(kind: "start")
        do {
            try await watchdog.race(
                in: lifecycleGate,
                onHang: { [weak self] phase in self?.onHang(phase) },
                onLate: { [weak self] in self?.closeLateService() }
            ) { [self] in
                lifecycle = watchdog
                defer { lifecycle = nil }
                do {
                    try await startTunnel0(startOptions)
                } catch {
                    // Nothing of a failed start stays up: BridgeOrchestrator
                    // leaves the bridges it started to its caller.
                    BridgeOrchestrator.stopAll()
                    throw error
                }
            }
        } catch let error as ServiceStartTimeout {
            #if os(macOS)
                if Variant.useSystemExtension {
                    xpcService?.markServiceNotReady(error)
                }
            #endif
            // VPN4TV: a start that failed ended in order: no exit-unclean
            // report for it (a hang has its own).
            journal.end("the start failed: \(LogPrivacy.redactLinks(error.localizedDescription))")
            session.end()
            reloadSystemSurfaces()
            throw error
        } catch {
            journal.end("the start failed: \(LogPrivacy.redactLinks(error.localizedDescription))")
            session.end()
            reloadSystemSurfaces()
            throw error
        }
    }

    private func writeLog(_ level: Int32, _ line: String) {
        commandServer?.writeMessage(level, message: line)
    }

    /// VPN4TV: ten seconds after a start, with the tunnel still up, the
    /// reports earlier sessions left go to bell (ReportUploader): from here
    /// too, since under on-demand the app may never be opened, and only from
    /// here in the macOS system extension, whose files the app cannot read.
    /// Off the Swift concurrency pool.
    private func scheduleReportUpload() {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.commandServer != nil, !self.stopping else { return }
            CrashReportManager.archivePendingExtensionReports()
            ReportUploader.uploadPending()
        }
    }

    private func startTunnel0(_ startOptions: [String: NSObject]?) async throws {
        // A stop or the watchdog may have come while it waited for the gate.
        try checkStop()
        setPhase("setup")
        let basePath: String
        let workingPath: String
        let tempPath: String

        #if os(macOS)
            if Variant.useSystemExtension {
                let containerURL = FileManager.default.homeDirectoryForCurrentUser
                basePath = containerURL.path
                workingPath = FilePath.workingDirectory.path
                tempPath = containerURL.appendingPathComponent("Temp").path
            } else {
                basePath = FilePath.sharedDirectory.relativePath
                workingPath = FilePath.workingDirectory.relativePath
                tempPath = FilePath.cacheDirectory.relativePath
            }
        #else
            basePath = FilePath.sharedDirectory.relativePath
            workingPath = FilePath.workingDirectory.relativePath
            tempPath = FilePath.cacheDirectory.relativePath
        #endif

        startOptionsURL = URL(fileURLWithPath: basePath).appendingPathComponent(ExtensionStartOptions.snapshotFileName)

        #if os(macOS)
            if Variant.useSystemExtension {
                let socketPath = basePath + "/command.sock"
                let machServiceName = AppConfiguration.systemExtensionMachServiceName
                xpcService = CommandXPCService(socketPath: socketPath)
                xpcListener = NSXPCListener(machServiceName: machServiceName)
                xpcListener.delegate = xpcService
            }
        #endif

        #if !os(tvOS)
            sessionIncludeAllNetworks = protocolConfiguration.includeAllNetworks
        #endif
        let effectiveOptions = try resolveStartOptions(startOptions)
        try applyStartOptions(effectiveOptions)
        ReportUploader.adopt(options: effectiveOptions)
        // After the marker of an earlier session has been looked at: this one begins.
        EndNotice.began()
        onDemand = (effectiveOptions[EndNotice.optionOnDemand] as? NSNumber)?.boolValue ?? false
        if effectiveOptions["configContent"] == nil {
            throw ExtensionStartupError("(packet-tunnel) error: missing configContent in tunnel options")
        }
        do {
            try persistStartOptions(effectiveOptions)
        } catch {
            throw ExtensionStartupError("(packet-tunnel) error: persist start options: \(error.localizedDescription)")
        }
        let options = LibboxSetupOptions()
        options.basePath = basePath
        options.workingPath = workingPath
        options.tempPath = tempPath

        options.logMaxLines = 3000
        options.debug = Variant.inDebug
        options.crashReportSource = "NetworkExtension"

        #if os(tvOS)
            if let port = effectiveOptions["commandServerPort"] as? NSNumber {
                options.commandServerListenPort = port.int32Value
            }
            if let secret = effectiveOptions["commandServerSecret"] as? String {
                options.commandServerSecret = secret
            }
        #endif

        #if os(macOS)
            options.oomKillerEnabled = (effectiveOptions["oomKillerEnabled"] as? NSNumber)?.boolValue ?? false
            let oomMemoryLimitMB = (effectiveOptions["oomMemoryLimitMB"] as? NSNumber)?.int64Value ?? 0
            options.oomMemoryLimit = oomMemoryLimitMB * 1024 * 1024
            options.oomKillerDisabled = !((effectiveOptions["oomKillerKillConnections"] as? NSNumber)?.boolValue ?? false)
        #else
            options.oomKillerEnabled = true
        #endif

        var setupError: NSError?
        LibboxSetup(options, &setupError)
        if let setupError {
            throw ExtensionStartupError("(packet-tunnel) error: setup service: \(setupError.localizedDescription)")
        }
        LibboxPromoteOOMDraft()

        // VPN4TV: this session's marker, with the memory sampled from now on
        // (SessionMarker). One an earlier session left (LibboxSetup has just
        // archived a Go crash that may explain it) goes out as an exit-unclean
        // report once the start has settled.
        session.begin(directory: URL(fileURLWithPath: workingPath), bridges: CrashUpload.bridges(effectiveOptions)) { [weak self] level, line in
            self?.writeLog(level, line)
        }
        // The core's kept lines exist once the command server below does.
        journal.begin(directory: URL(fileURLWithPath: workingPath)) { [weak self] in
            (kept: self?.commandServer?.keptLines() ?? "", xray: LibboxXrayProblems())
        }

        // VPN4TV: Russia direct. Its crash guard keeps its marks next to the
        // start options; a start of the tunnel is a new session for it.
        russiaDirect.configure(basePath: basePath) { content in
            var error: NSError?
            LibboxCheckConfig(content, &error)
            return error.map { $0.localizedDescription }
        }
        russiaDirect.newSession()

        setPhase("command-server")
        var error: NSError?
        let server = LibboxNewCommandServer(platformInterface, platformInterface, &error)
        if let error {
            throw ExtensionStartupError("(packet-tunnel): create command server error: \(error.localizedDescription)")
        }
        guard let server else {
            throw ExtensionStartupError("(packet-tunnel): create command server error: no server")
        }
        commandServer = server
        do {
            try server.start()
        } catch {
            throw ExtensionStartupError("(packet-tunnel): start command server error: \(error.localizedDescription)")
        }

        #if os(macOS)
            if Variant.useSystemExtension {
                xpcListener.resume()
                Self.logger.info("set Command Server")
                xpcService.commandServer = commandServer
            }
        #endif

        do {
            try checkStop()
            try await startService()
        } catch {
            #if os(macOS)
                if Variant.useSystemExtension {
                    xpcService.markServiceNotReady(error)
                }
            #endif
            throw error
        }
        // VPN4TV: what a reload that fails goes back to.
        lastGoodOptions = effectiveOptions
        writeMessage("(packet-tunnel): Here I stand")
        // VPN4TV: the memory line in the log the start has just cleared, the
        // bridges' logs from now on, and the reports of earlier sessions.
        session.setPhase("running")
        session.logMemoryNow()
        journal.started()
        bridgeLogs.start { [weak self] level, line in
            self?.writeLog(level, line)
        }
        scheduleReportUpload()
        #if os(macOS)
            if Variant.useSystemExtension {
                xpcService.markServiceReady()
            }
        #endif
        reloadSystemSurfaces()
    }

    /// VPN4TV: the Control Center control and the widgets read the tunnel's
    /// status anew, whatever started or stopped it (the app, the control, a
    /// widget, Shortcuts, on-demand): after a start, a failed start and a
    /// stop. Called while the system still reports the step under way; the
    /// widgets wait for it to settle (WidgetExtension/StatusWidget.swift).
    private func reloadSystemSurfaces() {
        VPN4TVWidgetState.reloadControls()
        VPN4TVWidgetState.reloadWidgets()
    }

    func writeMessage(_ message: String) {
        if let commandServer {
            commandServer.writeMessage(2, message: message)
        }
    }

    /// VPN4TV: one line for support after every start and reload: whether
    /// Russia direct is in and why not. Into the core's log (the Logs screen),
    /// after the start, since a start clears that log.
    private func logRussiaDirect(_ prepared: RussiaDirectRuntime.Prepared) {
        let line = prepared.line
        if prepared.warn {
            Self.logger.warning("\(line, privacy: .public)")
        } else {
            Self.logger.info("\(line, privacy: .public)")
        }
        // libbox log levels: 3 warn, 4 info.
        commandServer?.writeMessage(prepared.warn ? 3 : 4, message: (prepared.warn ? "WARN " : "INFO ") + line)
    }

    /// VPN4TV: a line for support per Outline dynamic key, after the start (a
    /// start clears the core's log), and which servers were taken out.
    private func logOutlineKeys(_ outcomes: [OutlineDynamicKeys.Outcome], left dead: Set<String>) {
        for outcome in outcomes {
            let line = OutlineDynamicKeys.line(outcome)
            let warn = outcome.state != .fetched
            if warn {
                Self.logger.warning("\(line, privacy: .public)")
            } else {
                Self.logger.info("\(line, privacy: .public)")
            }
            commandServer?.writeMessage(warn ? 3 : 4, message: (warn ? "WARN " : "INFO ") + line)
        }
        if !dead.isEmpty {
            let line = "servers without an Outline key, out of the groups for this session: \(dead.sorted().joined(separator: ", "))"
            Self.logger.warning("\(line, privacy: .public)")
            commandServer?.writeMessage(3, message: "WARN " + line)
        }
    }

    /// VPN4TV: the Outline keys that did not come before this start, fetched
    /// again 5 and 20 s after it, out through the server in use: the core's
    /// entry for it (OutlineDynamicKeys.Entry) takes the fetch there. A key
    /// that comes goes to the Outline bridge, restarted with it; a server that
    /// had no key and has one now comes back to the groups by a reload. As
    /// Android BoxService.fetchOutlineKeysAgain, which goes through its tun.
    /// `leftOut`: the ports of the servers this start took out of the groups.
    private func fetchOutlineKeysAgain(through entry: OutlineDynamicKeys.Entry?, ports: Set<Int>, leftOut: Set<Int>) {
        guard !ports.isEmpty else { return }
        guard #available(macOS 14.0, iOS 17.0, tvOS 17.0, *) else {
            writeLog(3, "WARN outline keys are not fetched again after the start on this system: that needs macOS 14, iOS 17 or tvOS 17")
            return
        }
        guard let entry else {
            writeLog(3, "WARN outline keys are not fetched again after the start: the core has no entry for it")
            return
        }
        let task = Task { [weak self] in
            var left = ports
            for pause in OutlineDynamicKeys.againPauses {
                try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
                guard !Task.isCancelled else { return }
                let again = await BridgeOrchestrator.fetchOutlineAgain(ports: left, through: entry)
                guard !Task.isCancelled, let self else { return }
                for outcome in again.outcomes {
                    let warn = outcome.state != .fetched
                    self.writeLog(warn ? 3 : 4, (warn ? "WARN " : "INFO ") + OutlineDynamicKeys.line(outcome, again: true))
                }
                if let error = again.restartError {
                    self.writeLog(3, "WARN outline bridge did not restart with the keys fetched after the start: \(error)")
                    return
                }
                // Measured against what this start left out, not against the
                // bridge's record, which a fetch of an earlier start may have
                // brought up to date while this one was starting.
                if again.applied, again.outcomes.contains(where: { $0.state == .fetched && leftOut.contains($0.port) }) {
                    self.writeLog(4, "INFO reloading: servers that had no Outline key have one now")
                    // A task of its own: the reload's start cancels this one.
                    Task { [weak self] in try? await self?.reloadService() }
                    return
                }
                left.subtract(again.outcomes.filter { $0.state == .fetched }.map(\.port))
                if left.isEmpty { return }
            }
        }
        locked { lockedOutlineAgain = task }
    }

    private func cancelOutlineKeysAgain() {
        let task: Task<Void, Never>? = locked {
            defer { lockedOutlineAgain = nil }
            return lockedOutlineAgain
        }
        task?.cancel()
    }

    /// VPN4TV: the step the start or reload under way is at, for its watchdog's report.
    private func setPhase(_ phase: String) {
        lifecycle?.phase = phase
        // VPN4TV: and in the session marker: where an extension the system
        // killed was.
        session.setPhase("\(lifecycle?.kind ?? "start"):\(phase)")
    }

    /// VPN4TV: a stop came, or the watchdog gave up on the start or reload under way.
    private var abandoned: Bool {
        stopping || lifecycle?.expired == true
    }

    /// VPN4TV: after every step that waits: a stop came, or the watchdog gave
    /// up on this start or reload. Then nothing more is started.
    private func checkStop() throws {
        if stopping {
            throw StartAbandoned("(packet-tunnel) the tunnel is stopping")
        }
        if let lifecycle, lifecycle.expired {
            throw StartAbandoned("(packet-tunnel) the watchdog gave up on this \(lifecycle.kind)")
        }
    }

    /// VPN4TV: the core's start or reload, on BlockingIO's queue rather than
    /// the Swift concurrency pool. What it started while a stop came or the
    /// watchdog gave up is closed again: nothing else would close it.
    private func startOrReloadService(_ content: String, _ options: LibboxOverrideOptions) async throws {
        guard let server = commandServer else {
            throw StartAbandoned("(packet-tunnel) the command server is closed")
        }
        try await BlockingIO.run {
            try server.startOrReloadService(content, options: options)
        }
        do {
            try checkStop()
        } catch {
            try? server.closeService()
            throw error
        }
    }

    /// VPN4TV: the watchdog gave up on a start or reload. A start of the core
    /// with Russia direct in costs the block a strike (its crash guard), as
    /// before. Swift only: the core may be what is stuck.
    private func onHang(_ phase: String) {
        Self.logger.error("start or reload timed out at \(phase, privacy: .public)")
        if phase.hasSuffix("service") {
            russiaDirect.startHung()
        }
    }

    /// VPN4TV: a start or reload the watchdog gave up on ended well after all.
    /// Its caller already has the error (a failed start, a cancelled tunnel):
    /// what it started goes.
    private func closeLateService() {
        Self.logger.warning("a start or reload the watchdog gave up on ended late; closing what it started")
        stopService()
    }

    /// `stage` prefixes the phases: "rollback:" for a failed reload going back.
    private func startService(_ stage: String = "") async throws {
        guard let configContent = tunnelOptions?["configContent"] as? String else {
            throw ExtensionStartupError("(packet-tunnel) error: missing configContent in tunnel options")
        }
        let startOptions = tunnelOptions
        // VPN4TV: the keys a fetch after the last start brings are not for this one.
        cancelOutlineKeysAgain()

        // VPN4TV: bring the embedded bridges (xray/outline/wireproxy/olcrtc) in
        // line with the profile BEFORE the sing-box service starts, so its
        // socks->loopback outbounds can reach them. The sidecar configs are passed
        // by the app in the tunnel options. Runs on both start and reload
        // (startService is the shared path); see BridgeOrchestrator.sync. No-op
        // when the profile uses no bridge transports.
        setPhase(stage + "bridges")
        do {
            try await BridgeOrchestrator.sync(
                xray: startOptions?[BridgeOrchestrator.optionXray] as? String,
                outline: startOptions?[BridgeOrchestrator.optionOutline] as? String,
                wireproxy: startOptions?[BridgeOrchestrator.optionWireproxy] as? String,
                olcrtc: startOptions?[BridgeOrchestrator.optionOlcrtc] as? String,
                trusttunnel: startOptions?[BridgeOrchestrator.optionTrustTunnel] as? String,
                servers: configContent,
                phase: { [weak self] phase in self?.setPhase(stage + phase) }
            )
        } catch {
            // VPN4TV: into the Logs screen too, not only the system log.
            writeLog(2, "ERROR (packet-tunnel) start bridges: \(error.localizedDescription)")
            throw ExtensionStartupError("(packet-tunnel) error: start bridges: \(error.localizedDescription)")
        }
        for line in BridgeOrchestrator.leftOut { writeLog(3, "WARN " + line) }
        try checkStop()

        // VPN4TV: a server whose Outline key never came has no bridge, and
        // every connection through it is refused (support case 2026-11-24).
        // It goes out of "select" and "auto" for this session; with no other
        // server the start stops with the reason instead of "Connected" with
        // nothing working (OutlineDynamicKeys.withoutServers).
        let outlineKeys = BridgeOrchestrator.outlineOutcomes
        let deadOutline = OutlineDynamicKeys.deadTags(config: configContent, outcomes: outlineKeys)
        guard let servedContent = OutlineDynamicKeys.withoutServers(deadOutline, config: configContent) else {
            for outcome in outlineKeys {
                writeLog(outcome.state == .fetched ? 4 : 3, (outcome.state == .fetched ? "INFO " : "WARN ") + OutlineDynamicKeys.line(outcome))
            }
            let details = outlineKeys.filter { $0.state == .none }.map { "\($0.host): \($0.reason ?? "")" }.joined(separator: "; ")
            throw ExtensionStartupError(
                // The extension bundles no strings of its own; Library's carry this one.
                String(localized: "Couldn’t get the Outline key: the site that gives it out can’t be reached from your network or answered with an error. Ask the key’s provider for a regular key that starts with ss://.", bundle: Bundle(for: ExtensionProvider.self))
                    + (details.isEmpty ? "" : "\n\n" + details)
            )
        }

        let options = LibboxOverrideOptions()
        // The bridges require the BridgeAuth pair; it goes into the config in
        // memory only, never into the stored profile. That is the base, the
        // config without Russia direct: what a start that fails with it is
        // retried with (RussiaDirectRuntime). VPN4TV: the outbounds to the
        // bridges go to this install's ports, where BridgeOrchestrator started
        // them (BridgePortBase).
        let served = BridgePortBase.servedPorts([
            BridgeOrchestrator.optionXray, BridgeOrchestrator.optionOutline, BridgeOrchestrator.optionWireproxy,
            BridgeOrchestrator.optionOlcrtc, BridgeOrchestrator.optionTrustTunnel,
        ].map { startOptions?[$0] as? String })
        let base = BridgePortBase.applyToSingbox(BridgeAuth.applyToSingbox(servedContent), served: served)
        let bridgePorts = BridgeCheck.portsOf(base)
        locked { lockedBridgePorts = bridgePorts }
        // VPN4TV: the keys that did not come are fetched again after the start
        // through the core's own entry (OutlineDynamicKeys.Entry), drawn right
        // before each start of the core so that its port is still free then.
        let againPorts = Set(outlineKeys.filter { $0.state != .fetched }.map(\.port))
        var fetchEntry: OutlineDynamicKeys.Entry?
        func withFetchEntry(_ content: String) -> String {
            fetchEntry = nil
            guard !againPorts.isEmpty, OutlineDynamicKeys.canFetchAgain, let entry = OutlineDynamicKeys.Entry.fresh(),
                  let with = OutlineDynamicKeys.withEntry(entry, config: content)
            else { return content }
            fetchEntry = entry
            return with
        }
        // VPN4TV: the core's start with `whole`. One server the core refuses
        // used to end the whole start (Android report 3UAWQN, 2026-12-25): the
        // start goes once more without the outbound its error names, and so on
        // up to OutboundSkip.max. Any other error, or one that leaves no way
        // out (not a server, the last one of a group), is thrown as it came.
        // The entry for the Outline keys adds no outbound: the numbers hold.
        refusedServers = [:]
        func startWithoutRefused(_ whole: String) async throws {
            var attempt = fakeAddresses.forStart(whole)
            var leftOut = 0
            while true {
                do {
                    try await startOrReloadService(withFetchEntry(attempt), options)
                    return
                } catch let error as StartAbandoned {
                    throw error
                } catch {
                    let words = error.localizedDescription
                    guard !abandoned, leftOut < OutboundSkip.max,
                          let index = OutboundSkip.failedIndex(words),
                          let next = OutboundSkip.without(attempt, index: index)
                    else { throw error }
                    leftOut += 1
                    attempt = next.config
                    let reason = LogPrivacy.redactLinks(OutboundSkip.reason(words))
                    refusedServers[next.tag] = reason
                    Self.logger.warning("the core refused one server, starting without it: \(reason, privacy: .public)")
                }
            }
        }
        setPhase(stage + "russia-direct")
        var routed = await russiaDirect.prepare(base, startOptions: startOptions)
        do {
            try checkStop()
            // VPN4TV: the core's start is the last part of the start or reload,
            // under the watchdog that covers all of it (startTunnel, reload).
            setPhase(stage + "service")
            try await startWithoutRefused(routed.content)
        } catch let error as StartAbandoned {
            russiaDirect.onStopped()
            throw error
        } catch {
            // A start that fails with Russia direct is retried without it; if
            // that fails too, the block was not the cause and the error is the
            // one the user saw before. Without it means with the torrents rule
            // alone: torrents go direct in every mode.
            let fallback = RussiaDirectRuntime.torrentsOnly(base, reason: "session")
            if routed.content == base || routed.content == fallback || abandoned {
                russiaDirect.onStopped()
                throw ExtensionStartupError("(packet-tunnel) error: start service: \(error.localizedDescription)")
            }
            Self.logger.warning("start with Russia direct failed, retrying without it: \(error.localizedDescription, privacy: .public)")
            do {
                setPhase(stage + "service:without-russia-direct")
                try await startWithoutRefused(fallback)
            } catch let retryError as StartAbandoned {
                russiaDirect.onStopped()
                throw retryError
            } catch let retryError {
                russiaDirect.onStopped()
                throw ExtensionStartupError("(packet-tunnel) error: start service: \(retryError.localizedDescription)")
            }
            russiaDirect.rolledBack(error.localizedDescription)
            routed = RussiaDirectRuntime.Prepared(
                content: fallback,
                state: "off (session: the start with it failed: \(error.localizedDescription))",
                warn: true
            )
        }
        logRussiaDirect(routed)
        logOutlineKeys(outlineKeys, left: deadOutline)
        // VPN4TV: after the start, which clears the core's log; the Logs screen
        // and Send to support carry it.
        for (tag, reason) in refusedServers.sorted(by: { $0.key < $1.key }) {
            writeLog(3, "WARN server left out for this session, the core refused it: \(tag): \(reason)")
        }
        fetchOutlineKeysAgain(
            through: fetchEntry, ports: againPorts,
            leftOut: Set(outlineKeys.filter { $0.state == .none }.map(\.port))
        )
        russiaDirect.onRunning(routed) { [weak self] in
            guard let self else { return false }
            return self.commandServer != nil && !self.stopping
        }
        // VPN4TV: what runs, for the app's self-checks (Android looks at the
        // config the same way).
        russiaDirect.publish(routed, usesFakeIp: routed.content.contains("\"dns-fakeip\""))
        #if os(macOS)
            if !Variant.useSystemExtension, commandServer?.needWIFIState() == true {
                locationManager = CLLocationManager()
                locationDelegate = stubLocationDelegate()
                locationManager!.delegate = locationDelegate
                locationManager!.requestLocation()
            }
        #endif
    }

    #if os(macOS)

        class stubLocationDelegate: NSObject, CLLocationManagerDelegate {
            func locationManagerDidChangeAuthorization(_: CLLocationManager) {}

            func locationManager(_: CLLocationManager, didUpdateLocations _: [CLLocation]) {}

            func locationManager(_: CLLocationManager, didFailWithError _: Error) {}
        }

    #endif

    func stopService() {
        cancelOutlineKeysAgain()
        do {
            try commandServer?.closeService()
        } catch {
            writeMessage("(packet-tunnel) stop service: \(error.localizedDescription)")
        }
        // VPN4TV: a stop in order, not a crash: Russia direct's crash guard comes off.
        russiaDirect.onStopped()
        // VPN4TV: stop the embedded bridges after the sing-box service closes.
        bridgeLogs.stop()
        BridgeOrchestrator.stopAll()
        platformInterface.reset()
    }

    /// VPN4TV: a reload with new options from the app. They are kept, and
    /// saved for starts by the system, only once the service runs with them.
    /// A reload that fails goes back to the options the service last ran with,
    /// and bridges whose config did not change keep running throughout. If
    /// even that does not start, the tunnel is cancelled with the error rather
    /// than left up without a service (Android: failReload, stopAndAlert).
    /// Nil when it reloaded, else what to tell the app.
    private func reload(_ options: [String: NSObject]) async -> Data? {
        do {
            try checkStop()
        } catch {
            return error.localizedDescription.data(using: .utf8)
        }
        guard commandServer != nil else {
            return "(packet-tunnel) reload: the tunnel is not running".data(using: .utf8)
        }
        writeMessage("(packet-tunnel) reloading service")
        reasserting = true
        defer {
            reasserting = false
        }
        let previous = lastGoodOptions
        do {
            try applyStartOptions(options)
            try await startService()
        } catch {
            // A stop or the watchdog ended it (the core may have failed under
            // the stop): nothing to go back to.
            if error is StartAbandoned || abandoned {
                return error.localizedDescription.data(using: .utf8)
            }
            Self.logger.error("reload failed: \(error.localizedDescription, privacy: .public)")
            guard let previous else {
                return failReload(error)
            }
            do {
                try applyStartOptions(previous)
                try await startService("rollback:")
            } catch let rollbackError {
                if rollbackError is StartAbandoned || abandoned {
                    return rollbackError.localizedDescription.data(using: .utf8)
                }
                Self.logger.error("the previous configuration did not start again: \(rollbackError.localizedDescription, privacy: .public)")
                return failReload(error)
            }
            writeMessage("(packet-tunnel) reload failed, the previous configuration runs again: \(error.localizedDescription)")
            session.setPhase("running")
            return "The new configuration did not start; the previous one runs again.\n\(error.localizedDescription)".data(using: .utf8)
        }
        lastGoodOptions = options
        session.setPhase("running")
        session.setBridges(CrashUpload.bridges(options))
        do {
            try persistStartOptions(options)
        } catch {
            Self.logger.warning("persist start options: \(error.localizedDescription, privacy: .public)")
        }
        return nil
    }

    /// VPN4TV: nothing could be restored after a failed reload: the tunnel
    /// goes down with the error (readable through fetchLastDisconnectError)
    /// instead of showing Connected with no service. stopTunnel follows.
    private func failReload(_ error: Error) -> Data? {
        reasserting = false
        cancelTunnelWithError(error)
        return "The new configuration did not start, nor did the previous one; the VPN is off.\n\(error.localizedDescription)".data(using: .utf8)
    }

    /// VPN4TV: the stop's reason in words, for the session's record.
    static func describe(_ reason: NEProviderStopReason) -> String {
        switch reason {
        case .none: return "no reason given"
        case .userInitiated: return "the user"
        case .providerFailed: return "the extension failed"
        case .noNetworkAvailable: return "no network"
        case .unrecoverableNetworkChange: return "a network change"
        case .providerDisabled: return "the extension disabled"
        case .authenticationCanceled: return "authentication canceled"
        case .configurationFailed: return "the configuration failed"
        case .idleTimeout: return "idle timeout"
        case .configurationDisabled: return "the configuration disabled"
        case .configurationRemoved: return "the configuration removed"
        case .superceded: return "another VPN took over"
        case .userLogout: return "the user logged out"
        case .userSwitch: return "the user switched"
        case .connectionFailed: return "the connection failed"
        case .sleep: return "the device went to sleep"
        case .appUpdate: return "an app update"
        default: return "reason \(reason.rawValue)"
        }
    }

    override open func stopTunnel(with reason: NEProviderStopReason) async {
        writeMessage("(packet-tunnel) stopping, reason: \(reason)")
        // VPN4TV: a start or reload under way gives up at its next step; the
        // stop waits for it to let go, but not for long (stopWait).
        stopping = true
        session.setPhase("stopping")
        // VPN4TV: how long each step took, in the system's log: a disconnect on
        // the Mac that took twenty seconds left no trace of what it waited for.
        let began = ProcessInfo.processInfo.systemUptime
        var steps: [String] = []
        func step(_ name: String) {
            steps.append("\(name) \(Int((ProcessInfo.processInfo.systemUptime - began) * 1000))")
        }
        defer { Self.logger.notice("stopped, ms from the command: \(steps.joined(separator: ", "), privacy: .public)") }
        let ownsGate = await lifecycleGate.acquire(timeout: Self.stopWait)
        step("gate")
        defer {
            if ownsGate { lifecycleGate.release() }
        }
        stopService()
        step("service")
        // VPN4TV: the record's last write, while the core's kept lines are still there.
        journal.end("stopped (\(Self.describe(reason)))")
        step("journal")
        if let server = commandServer {
            try? await Task.sleep(nanoseconds: 100 * NSEC_PER_MSEC)
            commandServer = nil
            // VPN4TV: the server waits for a connection that has said nothing
            // yet, two minutes if need be (gRPC's handshake). Not the
            // disconnect: what is left of it ends by itself.
            let inTime = await BlockingIO.run(atMost: Self.serverCloseWait) { server.close() }
            step(inTime ? "server" : "server (still closing)")
        }
        #if os(macOS)
            if Variant.useSystemExtension {
                xpcService?.markServiceNotReady(NSError(domain: "CommandXPC", code: -1, userInfo: [
                    NSLocalizedDescriptionKey: "Command server stopped",
                ]))
                xpcListener?.invalidate()
                xpcListener = nil
                xpcService?.commandServer = nil
                xpcService = nil
                UserServiceEndpointRegistry.shared.clear()
            }
            locationManager = nil
            locationDelegate = nil
        #endif
        reloadSystemSurfaces()
        // VPN4TV: the session ended in order.
        session.end()
        await EndNotice.ended(reason, onDemand: onDemand)
        step("end")
    }

    override open func handleAppMessage(_ messageData: Data) async -> Data? {
        // VPN4TV: Send to support asks for xray's lines and a check of the
        // bridges' ports, which only this process can give (SupportState).
        if messageData == SupportState.request {
            let ports = locked { lockedBridgePorts }
            let network = platformInterface.networkLine
            return await BlockingIO.run {
                var lines = [network] + SupportState.lines(bridgePorts: ports, base: BridgePortBase.current, xray: LibboxXrayProblems())
                // VPN4TV: the macOS system extension's storage is out of the
                // app's reach: the previous session goes with the answer.
                if Variant.useSystemExtension {
                    lines += SupportState.previousSession(RunJournal.previousSession(in: FilePath.workingDirectory, tunnelUp: true))
                }
                return SupportState.encode(lines)
            }
        }
        // VPN4TV: the crash reports were turned on or off, for the Mac's system extension.
        if ReportUploader.adopt(message: messageData) {
            return Data()
        }
        // VPN4TV: and so does what runs, for the app's self-checks (RussiaDirectDnsCheck).
        if messageData == RussiaDirectRuntime.stateRequest {
            return russiaDirect.publishedState
        }
        // VPN4TV: a request of the app to one of the key servers, made from
        // here because this process's connections do not ride the tunnel
        // (PastTunnel). Not gated with the reloads: it touches nothing of the service.
        if PastTunnel.isRequest(messageData) {
            return await PastTunnel.serve(messageData)
        }
        let options: [String: NSObject]
        do {
            options = try ExtensionStartOptions.decode(messageData)
        } catch {
            return error.localizedDescription.data(using: .utf8)
        }
        // VPN4TV: the newest options wait for the next reload, which serves
        // every request made before it read them. The watchdog is armed now:
        // the wait for the gate counts too.
        let ticket: Int = locked {
            reloadTickets += 1
            pendingReload = (reloadTickets, options)
            return reloadTickets
        }
        return await gatedReload { [self] in
            if servedReload.upTo >= ticket {
                return servedReload.answer
            }
            let pending: (ticket: Int, options: [String: NSObject])? = locked {
                defer { pendingReload = nil }
                return pendingReload
            }
            guard let pending else { return nil }
            let answer = await reload(pending.options)
            servedReload = (pending.ticket, answer)
            return answer
        }
    }

    /// VPN4TV: a reload asked over the command server (serviceReload) runs
    /// the options the service runs with, through the same gate and watchdog.
    func reloadService() async throws {
        let answer = await gatedReload { [self] in
            guard let options = lastGoodOptions else {
                return "(packet-tunnel) reload: the tunnel is not running".data(using: .utf8)
            }
            return await reload(options)
        }
        if let answer {
            throw ExtensionStartupError(String(decoding: answer, as: UTF8.self))
        }
    }

    /// VPN4TV: `body` in the gate, under a reload's watchdog. When the
    /// watchdog gives up, the core may hold no service, and nothing can be
    /// restored while it is stuck: the tunnel is cancelled with the error.
    private func gatedReload(_ body: @escaping () async -> Data?) async -> Data? {
        let watchdog = LifecycleWatchdog(kind: "reload")
        do {
            return try await watchdog.race(
                in: lifecycleGate,
                onHang: { [weak self] phase in self?.onHang(phase) },
                onLate: { [weak self] in self?.closeLateService() }
            ) { [self] () -> Data? in
                lifecycle = watchdog
                defer { lifecycle = nil }
                return await body()
            }
        } catch {
            reasserting = false
            cancelTunnelWithError(error)
            return error.localizedDescription.data(using: .utf8)
        }
    }

    override open func sleep() async {
        if let commandServer {
            commandServer.pause()
        }
        // VPN4TV: the TrustTunnel clients keep their own sessions to the endpoints.
        TrustTunnelBridge.notifySleep()
    }

    override open func wake() {
        if let commandServer {
            commandServer.wake()
        }
        TrustTunnelBridge.notifyWake()
    }
}

/// VPN4TV: start, reload and stop of the tunnel one at a time, in the order
/// they came. A waiter with a timeout gives up its place when it passes.
final class LifecycleGate: @unchecked Sendable {
    private let lock = NSLock()
    private var busy = false
    private var waiters: [(id: Int, resume: (Bool) -> Void)] = []
    private var nextID = 0

    /// Waits for the gate. False when `timeout` passed first: the caller goes
    /// on without it and must not release it.
    @discardableResult
    func acquire(timeout: TimeInterval? = nil) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            lock.lock()
            if !busy {
                busy = true
                lock.unlock()
                continuation.resume(returning: true)
                return
            }
            let id = nextID
            nextID += 1
            waiters.append((id, { continuation.resume(returning: $0) }))
            lock.unlock()
            guard let timeout else { return }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) { [self] in
                lock.lock()
                guard let index = waiters.firstIndex(where: { $0.id == id }) else {
                    lock.unlock()
                    return
                }
                let waiter = waiters.remove(at: index)
                lock.unlock()
                waiter.resume(false)
            }
        }
    }

    func release() {
        lock.lock()
        guard !waiters.isEmpty else {
            busy = false
            lock.unlock()
            return
        }
        let next = waiters.removeFirst()
        lock.unlock()
        next.resume(true)
    }
}

/// VPN4TV: one deadline for a whole start or reload of the tunnel (Android
/// BoxService's connect watchdog, 45 s), armed before anything else. A GCD
/// timer races the work and needs nothing from it. When it fires, the hang
/// report (the native threads, a goroutine dump and the phase the work was at)
/// goes out and the caller gets the error; the work keeps the gate until it
/// ends, and gives up at its next step. A work that still has not ended a little later is stuck
/// past saving: the process exits, so the next start gets a fresh Go runtime
/// (Android kills the process the same way).
final class LifecycleWatchdog: @unchecked Sendable {
    static let deadline: TimeInterval = 45
    /// The goroutine dump needs the Go runtime, which may be what is stuck.
    private static let dumpWait: TimeInterval = 3
    private static let uploadWait: TimeInterval = 5
    /// From the error to the caller to the exit, for a work that has not ended.
    private static let exitGrace: TimeInterval = 10
    private static let logger = Logger(category: "LifecycleWatchdog")

    /// "start" or "reload".
    let kind: String
    private let lock = NSLock()
    private var currentPhase = "queued"
    private var resolved = false
    private var fired = false
    private var ended = false

    init(kind: String) {
        self.kind = kind
    }

    /// The step the work is at.
    var phase: String {
        get { locked { currentPhase } }
        set { locked { currentPhase = newValue } }
    }

    /// The deadline passed: the work's result goes to nobody.
    var expired: Bool {
        locked { fired }
    }

    /// Runs `work` in `gate` against the deadline. `onHang` hears the phase
    /// when the deadline passes; `onLate` runs, still in the gate, when the
    /// work succeeds after that.
    func race<T>(
        in gate: LifecycleGate,
        onHang: @escaping (String) -> Void,
        onLate: @escaping () -> Void,
        _ work: @escaping () async throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            Task { [self] in
                await gate.acquire()
                let result: Result<T, Error>
                do {
                    let value = try await work()
                    result = .success(value)
                } catch {
                    result = .failure(error)
                }
                if claim(expiring: false) {
                    continuation.resume(with: result)
                } else if case .success = result {
                    onLate()
                }
                locked { ended = true }
                gate.release()
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + Self.deadline) { [self] in
                guard claim(expiring: true) else { return }
                let phase = phase
                onHang(phase)
                // VPN4TV: no hang report leaves the device while the person
                // has turned automatic reports off (Settings › Data and
                // privacy, ReportUploader.automaticUploadsEnabled).
                let reported = ReportUploader.automaticUploadsEnabled
                if reported {
                    report(phase)
                }
                continuation.resume(throwing: ServiceStartTimeout(
                    "(packet-tunnel) error: the \(kind) timed out after \(Int(Self.deadline)) s at \(phase)" + (reported ? "; report uploaded" : "")
                ))
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.exitGrace) { [self] in
                    guard !locked({ ended }) else { return }
                    Self.logger.error("the \(self.kind, privacy: .public) is still stuck at \(self.phase, privacy: .public); exiting")
                    _exit(0)
                }
            }
        }
    }

    /// Whoever comes first, the work or the deadline, answers the caller.
    private func claim(expiring: Bool) -> Bool {
        locked {
            if resolved { return false }
            resolved = true
            fired = expiring
            return true
        }
    }

    /// The hang report, sent before the caller hears of the timeout: the
    /// process may not outlive a failed start for long. Every step is bounded,
    /// each snapshot on a thread of its own, none on the Swift concurrency
    /// pool. VPN4TV: the native threads go first (hang-native): a Swift
    /// callback the core waits on (runBlocking) shows in the Go dump only as a
    /// goroutine in cgo. The goroutines come after, as on Android (hang-java,
    /// then hang): runtime.Stack(all) may block when the Go runtime is wedged.
    private func report(_ phase: String) {
        final class Box { var native: String?; var dump = "" }
        let box = Box()
        let memory = SessionMarker.shared.summary()
        let bridges = SessionMarker.shared.bridges
        let uploads = DispatchGroup()

        let snapped = DispatchSemaphore(value: 0)
        Thread {
            box.native = NativeCrashReporter.liveReportText()
            snapped.signal()
        }.start()
        if snapped.wait(timeout: .now() + Self.dumpWait) == .success, let native = box.native {
            uploads.enter()
            CrashUpload.upload(
                ReportUploader.hangNativeBody(native, kind: kind, phase: phase, memory: memory),
                kind: "hang-native", phase: "\(kind):\(phase)", bridges: bridges
            ) { _ in uploads.leave() }
        }

        let dumped = DispatchSemaphore(value: 0)
        Thread {
            box.dump = VTDebugGoroutineDump()
            dumped.signal()
        }.start()
        let trailer = "# vpn4tv watchdog kind=\(kind) phase=\(phase) deadline=\(Int(Self.deadline))s client=\(CrashUpload.client) core=\(CrashUpload.coreVersion) \(memory)\n"
        let body: String
        if dumped.wait(timeout: .now() + Self.dumpWait) == .success {
            body = box.dump + "\n" + trailer
        } else {
            body = "goroutine dump did not come within \(Int(Self.dumpWait)) s\n" + trailer
        }
        uploads.enter()
        CrashUpload.upload(body, kind: "hang", phase: "\(kind):\(phase)", bridges: bridges) { _ in uploads.leave() }
        _ = uploads.wait(timeout: .now() + Self.uploadWait)
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
