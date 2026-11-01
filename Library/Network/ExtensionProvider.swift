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
    public var tunnelOptions: [String: NSObject]?
    private var startOptionsURL: URL?
    /// VPN4TV: the tunnel is stopping; a failed start is not retried then.
    private var stopping = false
    private let russiaDirect = RussiaDirectRuntime.shared

    public struct OverridePreferences {
        public var includeAllNetworks: Bool = false
        public var systemProxyEnabled: Bool = true
        public var excludeDefaultRoute: Bool = false
        public var autoRouteUseSubRangesByDefault: Bool = false
        public var excludeAPNsRoute: Bool = false
    }

    public var overridePreferences: OverridePreferences?

    private func applyStartOptions(_ options: [String: NSObject]) throws {
        try ApplicationLocale.apply(options["locale"] as? String)
        tunnelOptions = options
        overridePreferences = OverridePreferences(
            includeAllNetworks: (options["includeAllNetworks"] as? NSNumber)?.boolValue ?? false,
            systemProxyEnabled: (options["systemProxyEnabled"] as? NSNumber)?.boolValue ?? true,
            excludeDefaultRoute: (options["excludeDefaultRoute"] as? NSNumber)?.boolValue ?? false,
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
        #if os(macOS)
            if Variant.useSystemExtension {
                NativeCrashReporter.installForCurrentProcess(
                    basePath: FileManager.default.homeDirectoryForCurrentUser
                        .appendingPathComponent("NativeCrash")
                )
            } else {
                NativeCrashReporter.installForCurrentProcess()
            }
        #else
            NativeCrashReporter.installForCurrentProcess()
        #endif
        LibboxReinstallCrashSignalHandlers()
        super.init()
    }

    override open func startTunnel(options startOptions: [String: NSObject]?) async throws {
        let basePath: String
        let workingPath: String
        let tempPath: String

        #if os(macOS)
            if Variant.useSystemExtension {
                let containerURL = FileManager.default.homeDirectoryForCurrentUser
                basePath = containerURL.path
                workingPath = containerURL.appendingPathComponent("Working").path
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

        let effectiveOptions = try resolveStartOptions(startOptions)
        try applyStartOptions(effectiveOptions)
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

        // VPN4TV: Russia direct. Its crash guard keeps its marks next to the
        // start options; a start of the tunnel is a new session for it.
        stopping = false
        russiaDirect.configure(basePath: basePath) { content in
            var error: NSError?
            LibboxCheckConfig(content, &error)
            return error.map { $0.localizedDescription }
        }
        russiaDirect.newSession()

        var error: NSError?
        commandServer = LibboxNewCommandServer(platformInterface, platformInterface, &error)
        if let error {
            throw ExtensionStartupError("(packet-tunnel): create command server error: \(error.localizedDescription)")
        }
        do {
            try commandServer!.start()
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
            try await startService()
        } catch {
            #if os(macOS)
                if Variant.useSystemExtension {
                    xpcService.markServiceNotReady(error)
                }
            #endif
            throw error
        }
        writeMessage("(packet-tunnel): Here I stand")
        #if os(macOS)
            if Variant.useSystemExtension {
                xpcService.markServiceReady()
            }
        #endif
        #if os(iOS)
            if #available(iOS 18.0, *) {
                ControlCenter.shared.reloadControls(ofKind: ExtensionProfile.controlKind)
            }
        #endif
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

    private func startServiceWithWatchdog(_ configContent: String, _ options: LibboxOverrideOptions) async throws {
        let timeoutSeconds: UInt64 = 20
        let server = commandServer
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await BlockingIO.run {
                    try server!.startOrReloadService(configContent, options: options)
                }
            }
            group.addTask {
                try await Task.sleep(nanoseconds: timeoutSeconds * NSEC_PER_SEC)
                CrashUpload.upload(VTDebugGoroutineDump(), kind: "hang")
                throw ServiceStartTimeout("service start timed out after \(timeoutSeconds)s; goroutine dump uploaded")
            }
            defer { group.cancelAll() }
            try await group.next()
        }
    }

    private func startService() async throws {
        guard let configContent = tunnelOptions?["configContent"] as? String else {
            throw ExtensionStartupError("(packet-tunnel) error: missing configContent in tunnel options")
        }

        // VPN4TV: bring the embedded bridges (xray/outline/wireproxy/olcrtc) in
        // line with the profile BEFORE the sing-box service starts, so its
        // socks->loopback outbounds can reach them. The sidecar configs are passed
        // by the app in the tunnel options. Runs on both start and reload
        // (startService is the shared path); see BridgeOrchestrator.sync. No-op
        // when the profile uses no bridge transports.
        do {
            try await BridgeOrchestrator.sync(
                xray: tunnelOptions?[BridgeOrchestrator.optionXray] as? String,
                outline: tunnelOptions?[BridgeOrchestrator.optionOutline] as? String,
                wireproxy: tunnelOptions?[BridgeOrchestrator.optionWireproxy] as? String,
                olcrtc: tunnelOptions?[BridgeOrchestrator.optionOlcrtc] as? String
            )
        } catch {
            throw ExtensionStartupError("(packet-tunnel) error: start bridges: \(error.localizedDescription)")
        }

        let options = LibboxOverrideOptions()
        // The bridges require the BridgeAuth pair; it goes into the config in
        // memory only, never into the stored profile. That is the base, the
        // config without Russia direct: what a start that fails with it is
        // retried with (RussiaDirectRuntime).
        let base = BridgeAuth.applyToSingbox(configContent)
        var routed = await russiaDirect.prepare(base, startOptions: tunnelOptions)
        do {
            // VPN4TV: watchdog — a hung libbox start would hang the NE until the
            // OS reaps it, invisible in the field. Race the (blocking) start
            // against a timeout; on timeout, upload a goroutine dump (kind=hang)
            // and fail cleanly so the tunnel errors out instead of wedging.
            try await startServiceWithWatchdog(routed.content, options)
        } catch let error as ServiceStartTimeout {
            // Not retried: a second wait would outlast what the system gives a
            // start. With Russia direct in, it costs the block (crash guard).
            if routed.guarded { russiaDirect.startHung() }
            throw ExtensionStartupError("(packet-tunnel) error: start service: \(error.localizedDescription)")
        } catch {
            // A start that fails with Russia direct is retried without it; if
            // that fails too, the block was not the cause and the error is the
            // one the user saw before. Without it means with the torrents rule
            // alone: torrents go direct in every mode.
            let fallback = RussiaDirectRuntime.torrentsOnly(base, reason: "session")
            if routed.content == base || routed.content == fallback || stopping {
                russiaDirect.onStopped()
                throw ExtensionStartupError("(packet-tunnel) error: start service: \(error.localizedDescription)")
            }
            Self.logger.warning("start with Russia direct failed, retrying without it: \(error.localizedDescription, privacy: .public)")
            do {
                try await startServiceWithWatchdog(fallback, options)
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
        russiaDirect.onRunning(routed) { [weak self] in
            guard let self else { return false }
            return self.commandServer != nil && !self.stopping
        }
        russiaDirect.publish(routed)
        #if os(macOS)
            if !Variant.useSystemExtension, commandServer!.needWIFIState() {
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
        do {
            try commandServer?.closeService()
        } catch {
            writeMessage("(packet-tunnel) stop service: \(error.localizedDescription)")
        }
        // VPN4TV: a stop in order, not a crash: Russia direct's crash guard comes off.
        russiaDirect.onStopped()
        // VPN4TV: stop the embedded bridges after the sing-box service closes.
        BridgeOrchestrator.stopAll()
        platformInterface.reset()
    }

    func reloadService() async throws {
        writeMessage("(packet-tunnel) reloading service")
        reasserting = true
        defer {
            reasserting = false
        }
        try await startService()
    }

    override open func stopTunnel(with reason: NEProviderStopReason) async {
        writeMessage("(packet-tunnel) stopping, reason: \(reason)")
        stopping = true
        stopService()
        if let server = commandServer {
            try? await Task.sleep(nanoseconds: 100 * NSEC_PER_MSEC)
            server.close()
            commandServer = nil
        }
        #if os(macOS)
            if Variant.useSystemExtension {
                xpcService.markServiceNotReady(NSError(domain: "CommandXPC", code: -1, userInfo: [
                    NSLocalizedDescriptionKey: "Command server stopped",
                ]))
                xpcListener.invalidate()
                xpcListener = nil
                xpcService.commandServer = nil
                xpcService = nil
                UserServiceEndpointRegistry.shared.clear()
            }
            locationManager = nil
            locationDelegate = nil
        #endif
        #if os(iOS)
            if #available(iOS 18.0, *) {
                ControlCenter.shared.reloadControls(ofKind: ExtensionProfile.controlKind)
            }
        #endif
    }

    override open func handleAppMessage(_ messageData: Data) async -> Data? {
        do {
            let options = try ExtensionStartOptions.decode(messageData)
            try applyStartOptions(options)
            try persistStartOptions(options)
            try await reloadService()
            return nil
        } catch {
            return error.localizedDescription.data(using: .utf8)
        }
    }

    override open func sleep() async {
        if let commandServer {
            commandServer.pause()
        }
    }

    override open func wake() {
        if let commandServer {
            commandServer.wake()
        }
    }
}
