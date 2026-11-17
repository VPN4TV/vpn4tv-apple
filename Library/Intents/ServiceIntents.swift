#if os(iOS) || os(macOS)
    import AppIntents
    import Foundation
    import Libbox
    import NetworkExtension

    // VPN4TV: the intents the app names as well as Siri and the Shortcuts app:
    // Start (the Siri tip on Home, the suggestion donated on Connect), Stop
    // (donated on Disconnect) and Connect to Server (donated on a change of
    // server). Only the intents extension registers them, through
    // VPN4TVIntentsPackage (IntentsExtension/IntentsExtension.swift): the app
    // declares no App Intents package, so its own App Intents metadata holds
    // none of them and the system runs them in the extension, without
    // launching the app. The other commands live in the extension itself
    // (IntentsExtension/Intents.swift). No dialog and no snippet here: a
    // dialog makes Shortcuts ask for a confirmation in an automation (upstream
    // 1d9b4b6); the new state or server is the value.

    /// The App Intents of this library, for the intents extension to include.
    @available(iOS 17.0, macOS 14.0, *)
    public struct VPN4TVIntentsPackage: AppIntentsPackage {}

    /// The errors the commands report, in the language of the running bundle
    /// (the extension's catalog carries them).
    public enum VPN4TVIntentError {
        public static func error(_ message: String) -> NSError {
            NSError(domain: "IntentsExtension", code: 0, userInfo: [NSLocalizedDescriptionKey: message])
        }

        /// No VPN configuration yet: the app has not been allowed to add it.
        /// On the iPhone and the iPad the app opens on Home and asks for the
        /// permission at the first Connect: the message says to press it.
        public static var vpnNotAllowed: NSError {
            #if os(iOS)
                error(String(localized: "Open VPN4TV and press Connect to allow the VPN."))
            #else
                error(String(localized: "Open VPN4TV and allow the VPN first."))
            #endif
        }

        public static var noKeys: NSError {
            error(String(localized: "Add a key in VPN4TV first."))
        }

        public static func keyNotFound(_ name: String) -> NSError {
            error(String(localized: "Key “\(name)” not found."))
        }

        static var noServers: NSError {
            error(String(localized: "No servers found in the key."))
        }

        static func serverNotFound(_ name: String) -> NSError {
            error(String(localized: "The current key has no server “\(name)”."))
        }

        static var notConnected: NSError {
            error(String(localized: "The VPN did not connect. Open VPN4TV to see why."))
        }

        static func switchFailed(_ reason: String) -> NSError {
            error(String(localized: "The server could not be switched: \(reason)"))
        }
    }

    /// The key a command runs with: the one chosen, else the one a shortcut
    /// saved by name before keys were entities, else the current one. Asks
    /// which only when there is no current key and more than one to choose
    /// from (`choices`: the keys the command can run with).
    @available(iOS 16.0, macOS 13.0, *)
    public func resolveIntentKey(
        _ key: KeyEntity?,
        legacyName: String?,
        choices: (([Profile]) -> [Profile])? = nil,
        parameter: IntentParameter<KeyEntity?>
    ) async throws -> Profile {
        let profiles = try await ProfileManager.list()
        if profiles.isEmpty {
            throw VPN4TVIntentError.noKeys
        }
        if let key {
            guard let chosen = profiles.first(where: { $0.id == Int64(key.id) }) else {
                throw VPN4TVIntentError.keyNotFound(key.name)
            }
            return chosen
        }
        // Shortcuts saved while the key was a name; "default" was the current
        // key before it became optional.
        if let legacyName, legacyName != "default" {
            guard let named = profiles.first(where: { $0.name == legacyName }) else {
                throw VPN4TVIntentError.keyNotFound(legacyName)
            }
            return named
        }
        let selectedID = await SharedPreferences.selectedProfileID.get()
        if let current = profiles.first(where: { $0.id == selectedID }) {
            return current
        }
        let candidates = choices?(profiles) ?? profiles
        if candidates.count <= 1 {
            // None left to choose from: the caller's own check says why.
            return candidates.first ?? profiles[0]
        }
        let chosen = try await parameter.requestDisambiguation(among: candidates.map(KeyEntity.init), dialog: "Which key?")
        guard let profile = candidates.first(where: { $0.id == Int64(chosen.id) }) else {
            throw VPN4TVIntentError.keyNotFound(chosen.name)
        }
        return profile
    }

    @available(iOS 16.0, macOS 13.0, *)
    public struct StartServiceIntent: AppIntent {
        public static var title: LocalizedStringResource = "Start VPN4TV"

        public static var description =
            IntentDescription("Start VPN4TV with the current key or with the one you choose.")

        public static var parameterSummary: some ParameterSummary {
            Summary("Start VPN4TV") {
                \.$key
            }
        }

        @available(iOS 27.0, macOS 27.0, *)
        public static var allowedExecutionTargets: IntentExecutionTargets {
            .appIntentsExtension
        }

        // VPN4TV: optional: Siri and the App Shortcut start with the current
        // key without asking (App Review 2.5.11).
        @Parameter(title: "Key", description: "If none is chosen, the current key is used.", requestValueDialog: "Which key?")
        public var key: KeyEntity?

        /// The key's name as shortcuts saved before keys were entities hold
        /// it ("default": the current key). Not in the summary: new shortcuts
        /// choose a key above.
        @Parameter(title: "Key Name")
        public var profile: String?

        public init() {}

        /// As the app donates it on Connect: with the key it connected with.
        public init(key: KeyEntity?) {
            self.key = key
        }

        public func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
            guard let extensionProfile = try await ExtensionProfile.load() else {
                throw VPN4TVIntentError.vpnNotAllowed
            }
            let chosen = try await resolveIntentKey(key, legacyName: profile, parameter: $key)
            var profileChanged = false
            if await SharedPreferences.selectedProfileID.get() != chosen.mustID {
                await SharedPreferences.selectedProfileID.set(chosen.mustID)
                profileChanged = true
            }
            let status = await extensionProfile.status
            if status == .connected {
                if !profileChanged {
                    return .result(value: true)
                }
                try await extensionProfile.reloadService()
            } else if status == .connecting || status == .reasserting, !profileChanged {
                // VPN4TV: already on its way up (a start, a reload, a change
                // of network) with the key asked for: done, silently. A
                // restart would only stop it, and a start under way can hold
                // the stop for long.
                return .result(value: true)
            } else if status.isConnected {
                // Disconnecting, or another key: down first, then up.
                try await extensionProfile.restart()
            } else {
                try await extensionProfile.start()
            }
            return .result(value: true)
        }
    }

    @available(iOS 16.0, macOS 13.0, *)
    public struct StopServiceIntent: AppIntent {
        public static var title: LocalizedStringResource = "Stop VPN4TV"

        public static var description =
            IntentDescription("Stop VPN4TV")

        public static var parameterSummary: some ParameterSummary {
            Summary("Stop VPN4TV")
        }

        @available(iOS 27.0, macOS 27.0, *)
        public static var allowedExecutionTargets: IntentExecutionTargets {
            .appIntentsExtension
        }

        public init() {}

        public func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
            guard let extensionProfile = try await ExtensionProfile.load() else {
                return .result(value: false)
            }
            try await extensionProfile.stop()
            return .result(value: false)
        }
    }

    /// VPN4TV: «Подключить VPN4TV к …»: a running VPN switches to the server as
    /// the server list does (selectOutbound); a stopped one connects and then
    /// switches. Without a server Siri offers «Авто (лучший)» and the server
    /// chosen last. The server is the value.
    @available(iOS 16.0, macOS 13.0, *)
    public struct ConnectServerIntent: AppIntent {
        public static var title: LocalizedStringResource = "Connect VPN4TV to Server"

        public static var description =
            IntentDescription("Connect VPN4TV to the server you choose. A running VPN switches to it.")

        public static var parameterSummary: some ParameterSummary {
            Summary("Connect VPN4TV to \(\.$server)")
        }

        @available(iOS 27.0, macOS 27.0, *)
        public static var allowedExecutionTargets: IntentExecutionTargets {
            .appIntentsExtension
        }

        @Parameter(title: "Server", description: "If none is chosen, Siri offers Auto (Best) and the server chosen last.", requestValueDialog: "Which server?")
        public var server: ServerEntity?

        public init() {}

        /// As the app donates it when the person picks a server.
        public init(server: ServerEntity) {
            self.server = server
        }

        public func perform() async throws -> some IntentResult & ReturnsValue<ServerEntity> {
            guard let extensionProfile = try await ExtensionProfile.load() else {
                throw VPN4TVIntentError.vpnNotAllowed
            }
            guard let key = try await VPN4TVServers.currentKey() else {
                throw VPN4TVIntentError.noKeys
            }
            guard let list = await VPN4TVServers.list(of: key), !list.tags.isEmpty else {
                throw VPN4TVIntentError.noServers
            }
            let target: ServerEntity
            if let server {
                target = server
            } else {
                let choices = VPN4TVServers.defaultChoices(list).map(ServerEntity.init)
                if choices.count > 1 {
                    target = try await $server.requestDisambiguation(among: choices, dialog: "Which server?")
                } else if let only = choices.first {
                    target = only
                } else {
                    target = try await $server.requestValue("Which server?")
                }
            }
            guard list.tags.contains(target.id) else {
                throw VPN4TVIntentError.serverNotFound(target.id)
            }
            try await VPN4TVServers.select(target.id, in: list, profile: extensionProfile)
            return .result(value: target)
        }
    }

    @available(iOS 16.0, macOS 13.0, *)
    extension VPN4TVServers {
        /// How long a stopped VPN may take to come up before the switch gives
        /// up: the start's own preparation takes up to about 7 s (a key's
        /// refresh, the DNS probe, the names), the tunnel a few more. A
        /// shortcut has about 30 s in all.
        private static let connectWait: TimeInterval = 20
        /// How long the core's command server may take to answer once the
        /// tunnel is up.
        private static let selectWait: TimeInterval = 6

        /// Switches the tunnel to a server; a VPN that is off is connected
        /// first. The core keeps the choice for the next start (its cache
        /// file), as it does for the server list's.
        @MainActor
        public static func select(_ tag: String, in list: List, profile: ExtensionProfile) async throws {
            let started = ProcessInfo.processInfo.systemUptime
            // The pick so far (recorded on iOS only; nil elsewhere): a real switch closes the open connections.
            let previous = VPN4TVWidgetState.currentServer()?.selected
            switch profile.liveStatus {
            case .connected, .reasserting:
                break
            case .connecting:
                try await waitConnected(profile, since: started, startedHere: false)
            default:
                if profile.liveStatus == .disconnecting {
                    while profile.liveStatus == .disconnecting,
                          ProcessInfo.processInfo.systemUptime - started < ExtensionProvider.stopDuration
                    {
                        try await Task.sleep(nanoseconds: 300 * NSEC_PER_MSEC)
                    }
                }
                try await profile.start()
                try await waitConnected(profile, since: ProcessInfo.processInfo.systemUptime, startedHere: true)
            }
            try await selectOutbound(group: list.group, tag: tag, previous: previous)
            VPN4TVWidgetState.recordServer(selected: tag, autoPick: nil)
        }

        /// Until the system reports the tunnel up. A start that fell back to
        /// disconnected (after a moment, when the system has taken it) failed.
        @MainActor
        private static func waitConnected(_ profile: ExtensionProfile, since start: TimeInterval, startedHere: Bool) async throws {
            while true {
                let status = profile.liveStatus
                if status == .connected || status == .reasserting {
                    return
                }
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                if elapsed >= connectWait || (startedHere && status == .disconnected && elapsed >= 3) || status == .invalid {
                    throw VPN4TVIntentError.notConnected
                }
                try await Task.sleep(nanoseconds: 300 * NSEC_PER_MSEC)
            }
        }

        /// The server list's switch, retried while the core's command server
        /// comes up after a start.
        private static func selectOutbound(group: String, tag: String, previous: String?) async throws {
            let deadline = ProcessInfo.processInfo.systemUptime + selectWait
            while true {
                do {
                    try await Task.detached(priority: .userInitiated) {
                        guard let client = LibboxNewStandaloneCommandClient() else {
                            throw VPN4TVIntentError.error(String(localized: "The VPN session is unavailable."))
                        }
                        try CommandTarget.selectServer(client, group: group, tag: tag, previous: previous)
                    }.value
                    return
                } catch {
                    if ProcessInfo.processInfo.systemUptime >= deadline {
                        throw VPN4TVIntentError.switchFailed(error.localizedDescription)
                    }
                    try await Task.sleep(nanoseconds: 500 * NSEC_PER_MSEC)
                }
            }
        }
    }
#endif
