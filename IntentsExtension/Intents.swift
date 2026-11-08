import AppIntents
import Foundation
import Library

// VPN4TV: VPN4TV in the titles the Shortcuts app and Siri show, in place of
// sing-box, translated in this extension's Localizable.xcstrings, as are the
// errors (Library's own, which this extension's bundle has to carry too: their
// String(localized:) looks in the running bundle). Start, Stop and Connect to
// Server, the keys and the servers are in Library (Intents/), for the app to
// name them; this extension registers them (IntentsExtension.swift).

private var vpnNotAllowedError: NSError {
    VPN4TVIntentError.vpnNotAllowed
}

private func shortcutError(_ message: String) -> NSError {
    VPN4TVIntentError.error(message)
}

struct RestartServiceIntent: AppIntent {
    static var title: LocalizedStringResource = "Restart VPN4TV"

    static var description =
        IntentDescription("Restart VPN4TV")

    static var parameterSummary: some ParameterSummary {
        Summary("Restart VPN4TV")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        guard let extensionProfile = try await ExtensionProfile.load() else {
            throw vpnNotAllowedError
        }
        if await extensionProfile.status == .connected {
            try await extensionProfile.reloadService()
        } else if await extensionProfile.status.isConnected {
            try await extensionProfile.restart()
        } else {
            try await extensionProfile.start()
        }
        return .result(value: true)
    }
}

struct ToggleServiceIntent: AppIntent {
    static var title: LocalizedStringResource = "Toggle VPN4TV"

    static var description =
        IntentDescription("Toggle VPN4TV")

    static var parameterSummary: some ParameterSummary {
        Summary("Toggle VPN4TV")
    }

    // VPN4TV: silent, as Start, Stop and Restart: upstream dropped the intents'
    // dialogs because a dialog makes Shortcuts ask for a confirmation
    // (1d9b4b6), and Toggle is the one most likely to run from an automation.
    // The new state is its value.
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        guard let extensionProfile = try await ExtensionProfile.load() else {
            throw vpnNotAllowedError
        }
        if await extensionProfile.status.isConnected {
            try await extensionProfile.stop()
            return .result(value: false)
        } else {
            try await extensionProfile.start()
            return .result(value: true)
        }
    }
}

struct GetServiceStatus: AppIntent {
    static var title: LocalizedStringResource = "Is VPN4TV Running"

    static var description =
        IntentDescription("Is VPN4TV Running")

    static var parameterSummary: some ParameterSummary {
        Summary("Is VPN4TV Running")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        guard let extensionProfile = try await ExtensionProfile.load() else {
            return .result(value: false)
        }
        return await .result(value: extensionProfile.status.isConnected)
    }
}

struct GetCurrentProfile: AppIntent {
    static var title: LocalizedStringResource = "Get Current VPN4TV Key"

    static var description =
        IntentDescription("Get Current VPN4TV Key")

    static var parameterSummary: some ParameterSummary {
        Summary("Get Current VPN4TV Key")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let profile = try await ProfileManager.get(SharedPreferences.selectedProfileID.get()) else {
            throw shortcutError(String(localized: "No key is selected."))
        }
        return .result(value: profile.name)
    }
}

struct UpdateProfileIntent: AppIntent {
    static var title: LocalizedStringResource = "Update VPN4TV Key"

    static var description =
        IntentDescription("Update the current VPN4TV key or the one you choose.")

    static var parameterSummary: some ParameterSummary {
        Summary("Update VPN4TV Key") {
            \.$key
        }
    }

    // VPN4TV: optional, as in Start: without it the current key is updated.
    // A key entity, among the keys with a link to update from.
    @Parameter(title: "Key", description: "If none is chosen, the current key is used.", requestValueDialog: "Which key?", optionsProvider: RemoteKeyOptionsProvider())
    var key: KeyEntity?

    /// The key's name as shortcuts saved before keys were entities hold it.
    /// Not in the summary.
    @Parameter(title: "Key Name")
    var profile: String?

    init() {}
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        let chosen = try await resolveIntentKey(key, legacyName: profile, choices: { $0.filter { $0.type == .remote } }, parameter: $key)
        if chosen.type != .remote {
            throw shortcutError(String(localized: "This key has no link to update from."))
        }
        try await chosen.updateRemoteProfile()
        return .result(value: true)
    }
}

/// The keys Update can update: those with a link.
struct RemoteKeyOptionsProvider: DynamicOptionsProvider {
    func results() async throws -> [KeyEntity] {
        try await ProfileManager.listRemote().map(KeyEntity.init)
    }
}

struct ServiceShortcuts: AppShortcutsProvider {
    // VPN4TV: the phrases are translated in <language>.lproj/AppShortcuts.strings
    // (not a catalog, which Xcode takes only from iOS 17 and macOS 14), with
    // the everyday ways to say them («Включи…», «Подключи…»); Start and Stop
    // as a pair of symbols, Toggle as power, Update key as in the app. Start's
    // first phrase is the one the Siri tip on Home shows («Включи VPN4TV»).
    // By importance: connect, disconnect, the server, the state, then the
    // rest. Connect to Server has no phrase with the server in it: such a
    // phrase needs updateAppShortcutParameters() whenever the servers change,
    // which only this extension could call; without a server named Siri
    // offers «Авто (лучший)» and the server chosen last, and takes a server's
    // name or country by voice.
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartServiceIntent(),
            phrases: [
                "Turn on \(.applicationName)",
                "Start \(.applicationName)",
                "Connect \(.applicationName)",
            ],
            shortTitle: "Start",
            systemImageName: "play.fill"
        )
        AppShortcut(
            intent: StopServiceIntent(),
            phrases: [
                "Stop \(.applicationName)",
                "Turn off \(.applicationName)",
                "Disconnect \(.applicationName)",
            ],
            shortTitle: "Stop",
            systemImageName: "stop.fill"
        )
        AppShortcut(
            intent: ConnectServerIntent(),
            phrases: [
                "Connect \(.applicationName) to a server",
                "Change \(.applicationName) server",
            ],
            shortTitle: "Change Server",
            systemImageName: "server.rack"
        )
        AppShortcut(
            intent: ShowServiceStatusIntent(),
            phrases: [
                "Is \(.applicationName) running",
                "\(.applicationName) status",
            ],
            shortTitle: "Status",
            systemImageName: "checkmark.shield"
        )
        AppShortcut(
            intent: RestartServiceIntent(),
            phrases: ["Restart \(.applicationName)"],
            shortTitle: "Restart",
            systemImageName: "arrow.triangle.2.circlepath"
        )
        AppShortcut(
            intent: ToggleServiceIntent(),
            phrases: ["Toggle \(.applicationName)"],
            shortTitle: "Toggle",
            systemImageName: "power"
        )
        AppShortcut(
            intent: UpdateProfileIntent(),
            phrases: ["Update \(.applicationName) key"],
            shortTitle: "Update Key",
            systemImageName: "arrow.clockwise"
        )
    }
}
