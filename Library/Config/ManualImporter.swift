import Foundation
import Libbox

// VPN4TV: import a pasted key/subscription (text field on iOS/macOS, or the
// LAN web form on tvOS), and the bot's answer in onboarding. As Android's
// ProfileImporter: every line on its own, a subscription URL (http/https) is
// fetched, anything else goes in as it is; with a URL among them the profile
// is a remote one that auto-updates (the first URL), else a local one. Our own
// vpn4tv:// link is unwrapped first, line by line. The same single
// subscription URL again updates the profile that has it instead of adding a
// copy. Shared by PasteImportView, LanImportServer, ProxyURIImporter and
// onboarding.
public enum ManualImporter {
    public struct Imported {
        public let name: String
        public let profileID: Int64?
        /// The subscription was there already: it was updated and selected.
        public let existing: Bool
    }

    /// Returns the profile name. Throws on empty/invalid input.
    @discardableResult
    public static func importText(_ raw: String) async throws -> String {
        try await importEntries(lines(of: raw)).name
    }

    /// The non-empty lines of a paste, a vpn4tv:// line replaced by what it wraps.
    static func lines(of raw: String) -> [String] {
        func split(_ text: String) -> [String] {
            text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        return split(raw).flatMap { line in
            ProxyParser.decodeVpn4tvLink(line).map(split) ?? [line]
        }
    }

    /// Entries as onboarding gets them from the bot, or the lines of a paste:
    /// http(s) ones are fetched (`attempts` times, each heard by `onAttempt`),
    /// the others go in as they are. `fallbackName` names the profile when the
    /// subscription gives no title (onboarding: the Telegram name). The new or
    /// updated profile is the selected one.
    @discardableResult
    public static func importEntries(_ raw: [String], fallbackName: String? = nil, attempts: Int = 1,
                                     onAttempt: ((Int) async -> Void)? = nil) async throws -> Imported
    {
        let entries = raw.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !entries.isEmpty else {
            throw NSError(domain: "ManualImporter", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: String(localized: "Paste a key or subscription link")])
        }

        // VPN4TV: the same subscription again (onboarding once more, the link
        // pasted twice): update the profile that has it, keeping its name.
        if entries.count == 1, isURL(entries[0]),
           let existing = try await ProfileManager.listRemote().first(where: { $0.remoteURL == entries[0] })
        {
            try await SubscriptionUpdater.update(existing, attempts: attempts, onAttempt: onAttempt)
            if let id = existing.id {
                await SharedPreferences.selectedProfileID.set(id)
            }
            return Imported(name: existing.name, profileID: existing.id, existing: true)
        }

        let headers = await HwidService.deviceHeaders()
        var combined = ""
        var remoteURL: String?
        var fetchedFirst: SubscriptionFetchResult?
        for entry in entries {
            if isURL(entry) {
                let fetched = try await SubscriptionInfo.fetch(entry, headers: headers, attempts: attempts, onAttempt: onAttempt)
                combined += fetched.content + "\n"
                if remoteURL == nil {
                    remoteURL = entry
                    fetchedFirst = fetched
                }
            } else {
                combined += entry + "\n"
            }
        }

        let proxies = ProxyParser.parseSubscription(combined)
        try requireProxies(proxies)
        let generated = try ConfigGenerator.generateFull(proxies)
        try check(generated.singbox)

        let baseName: String
        if let title = fetchedFirst?.title {
            baseName = title
        } else if let fallbackName, !fallbackName.isEmpty {
            baseName = fallbackName
        } else if let remoteURL {
            baseName = URL(string: remoteURL)?.host ?? "VPN4TV Subscription"
        } else {
            baseName = proxies.first.map { $0.tag.isEmpty ? "Imported" : $0.tag } ?? "Imported"
        }
        let name = try await ProfileManager.uniqueName(baseName)
        let relPath = try await writeConfig(generated)
        let profile = Profile(
            name: name, type: remoteURL == nil ? .local : .remote, path: relPath, remoteURL: remoteURL,
            autoUpdate: remoteURL != nil, autoUpdateInterval: Int32(max(60, (fetchedFirst?.updateIntervalHours ?? 0) * 60)),
            lastUpdated: Date()
        )
        try await ProfileManager.create(profile)
        if let id = profile.id {
            await SubscriptionInfo.persist(fetchedFirst?.userInfo, profileID: id)
            await SubscriptionInfo.persistRuDirect(fetchedFirst?.ruDirect, profileID: id)
            await SharedPreferences.selectedProfileID.set(id)
        }
        return Imported(name: name, profileID: profile.id, existing: false)
    }

    private static func isURL(_ entry: String) -> Bool {
        let lower = entry.lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://")
    }

    private static func writeConfig(_ generated: GeneratedConfig) async throws -> String {
        let nextID = try await ProfileManager.nextID()
        let relPath = "configs/config_\(nextID).json"
        try await BlockingIO.run {
            let dir = FilePath.sharedDirectory.appendingPathComponent("configs", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let absPath = FilePath.sharedDirectory.appendingPathComponent(relPath).path
            try ConfigGenerator.writeAll(configPath: absPath, generated)
        }
        return relPath
    }

    private static func requireProxies(_ proxies: [ProxyConfig]) throws {
        guard !proxies.isEmpty else {
            throw NSError(domain: "ManualImporter", code: -2,
                          userInfo: [NSLocalizedDescriptionKey: String(localized: "No servers found in the subscription.")])
        }
    }

    private static func check(_ singbox: String) throws {
        var err: NSError?
        LibboxCheckConfig(singbox, &err)
        if let err { throw err }
    }
}
