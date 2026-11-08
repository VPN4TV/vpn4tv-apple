import AppIntents
import Foundation
import Library

// VPN4TV: VPN4TV in the titles the Shortcuts app and Siri show, in place of
// sing-box, translated in this extension's Localizable.xcstrings, as are the
// errors (Library's own, which this extension's bundle has to carry too: their
// String(localized:) looks in the running bundle).
private func shortcutError(_ message: String) -> NSError {
    NSError(domain: "IntentsExtension", code: 0, userInfo: [NSLocalizedDescriptionKey: message])
}

/// No VPN configuration yet: the app has not been allowed to add it.
private var vpnNotAllowedError: NSError {
    shortcutError(String(localized: "Open VPN4TV and allow the VPN first."))
}

private var noKeysError: NSError {
    shortcutError(String(localized: "Add a key in VPN4TV first."))
}

private func keyNotFoundError(_ name: String) -> NSError {
    shortcutError(String(localized: "Key “\(name)” not found."))
}

/// The key a command runs with: the one named, else the current one. Asks
/// which only when there is no current key and more than one to choose from
/// (`choices`: the keys the command can run with).
private func resolveKey(
    _ name: String?,
    choices: (([Profile]) -> [Profile])? = nil,
    parameter: IntentParameter<String?>
) async throws -> Profile {
    let profiles = try await ProfileManager.list()
    if profiles.isEmpty {
        throw noKeysError
    }
    if let name {
        if let named = profiles.first(where: { $0.name == name }) {
            return named
        }
        // Shortcuts saved before the key became optional pass "default" for
        // the current key.
        if name != "default" {
            throw keyNotFoundError(name)
        }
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
    let chosen = try await parameter.requestDisambiguation(among: candidates.map(\.name), dialog: "Which key?")
    guard let profile = candidates.first(where: { $0.name == chosen }) else {
        throw keyNotFoundError(chosen)
    }
    return profile
}

struct StartServiceIntent: AppIntent {
    static var title: LocalizedStringResource = "Start VPN4TV"

    static var description =
        IntentDescription("Start VPN4TV with the current key or with the one you choose.")

    static var parameterSummary: some ParameterSummary {
        Summary("Start VPN4TV") {
            \.$profile
        }
    }

    // VPN4TV: optional: Siri and the App Shortcut start with the current key
    // without asking (App Review 2.5.11); "default" is no longer offered.
    @Parameter(title: "Key", description: "If none is chosen, the current key is used.", requestValueDialog: "Which key?", optionsProvider: ProfileProvider())
    var profile: String?

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        guard let extensionProfile = try await ExtensionProfile.load() else {
            throw vpnNotAllowedError
        }
        let key = try await resolveKey(profile, parameter: $profile)
        var profileChanged = false
        if await SharedPreferences.selectedProfileID.get() != key.mustID {
            await SharedPreferences.selectedProfileID.set(key.mustID)
            profileChanged = true
        }
        let status = await extensionProfile.status
        if status == .connected {
            if !profileChanged {
                return .result(value: true)
            }
            try await extensionProfile.reloadService()
        } else if status == .connecting || status == .reasserting, !profileChanged {
            // VPN4TV: already on its way up (a start, a reload, a change of
            // network) with the key asked for: done, silently. A restart would
            // only stop it, and a start under way can hold the stop for long.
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

struct StopServiceIntent: AppIntent {
    static var title: LocalizedStringResource = "Stop VPN4TV"

    static var description =
        IntentDescription("Stop VPN4TV")

    static var parameterSummary: some ParameterSummary {
        Summary("Stop VPN4TV")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        guard let extensionProfile = try await ExtensionProfile.load() else {
            return .result(value: false)
        }
        try await extensionProfile.stop()
        return .result(value: false)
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
            \.$profile
        }
    }

    // VPN4TV: optional, as in Start: without it the current key is updated.
    @Parameter(title: "Key", description: "If none is chosen, the current key is used.", requestValueDialog: "Which key?", optionsProvider: RemoteProfileProvider())
    var profile: String?

    init() {}
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        let key = try await resolveKey(profile, choices: { $0.filter { $0.type == .remote } }, parameter: $profile)
        if key.type != .remote {
            throw shortcutError(String(localized: "This key has no link to update from."))
        }
        try await key.updateRemoteProfile()
        return .result(value: true)
    }
}

class ProfileProvider: DynamicOptionsProvider {
    func results() async throws -> [String] {
        try await ProfileManager.list().map(\.name)
    }
}

class RemoteProfileProvider: DynamicOptionsProvider {
    func results() async throws -> [String] {
        try await ProfileManager.listRemote().map(\.name)
    }
}

struct ServiceShortcuts: AppShortcutsProvider {
    // VPN4TV: the phrases are translated in <language>.lproj/AppShortcuts.strings
    // (not a catalog, which Xcode takes only from iOS 17 and macOS 14), with
    // the everyday ways to say them («Включи…», «Подключи…»); Start and Stop
    // as a pair of symbols, Toggle as power, Update key as in the app.
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartServiceIntent(),
            phrases: [
                "Start \(.applicationName)",
                "Turn on \(.applicationName)",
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
