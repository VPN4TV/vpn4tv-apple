import Foundation
import Libbox

// VPN4TV: import a pasted key/subscription (text field on iOS/macOS, or the
// LAN web form on tvOS), and the bot's answer in onboarding. As Android's
// ProfileImporter: every line on its own, a subscription URL (http/https) is
// fetched, anything else goes in as it is; with a URL among them the profile
// is a remote one that auto-updates (the first URL), else a local one. Our own
// vpn4tv:// link is unwrapped first, line by line. The same single
// subscription URL again updates the profile that has it instead of adding a
// copy. Shared by PasteImportView, LanImportServer, ProxyURIImporter,
// onboarding, and on the iPhone and the iPad by a key dropped on the key list
// or Home, the keys' Paste button and a key shared from another app
// (VPN4TVKeyImport, VPN4TVShareInbox).
public enum ManualImporter {
    public struct Imported {
        public let name: String
        public let profileID: Int64?
        /// The subscription was there already: it was updated and selected.
        public let existing: Bool
    }

    /// Returns the profile name. Throws on empty/invalid input.
    @discardableResult
    public static func importText(_ raw: String, name: String? = nil) async throws -> String {
        let entries = lines(of: raw)
        if entries.contains(where: LanImportServer.isPageAddress) {
            throw NSError(domain: "ManualImporter", code: -3, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "This is the address of the page itself, not a key. Paste your key or a link to it."),
            ])
        }
        return try await importEntries(entries, fallbackName: name).name
    }

    /// VPN4TV: what a paste holds before it is added, as the import will read
    /// it, without the network: the paste screen says it while it is typed
    /// (HIG, entering data: validate dynamically), the keys' Paste button
    /// adds only a key.
    public enum Preview: Equatable {
        case empty
        /// Server keys or a configuration ProxyParser reads: its servers.
        case servers(Int)
        /// A key's link (https://), at this host: its servers come with it.
        case link(String)
        case notAKey
    }

    public static func preview(_ raw: String) -> Preview {
        let entries = lines(of: raw)
        guard !entries.isEmpty else {
            return .empty
        }
        if let link = entries.first(where: isURL) {
            return .link(host(of: link))
        }
        // As importEntries puts them together.
        let count = ProxyParser.parseSubscription(entries.map { $0 + "\n" }.joined()).count
        return count > 0 ? .servers(count) : .notAKey
    }

    /// The non-empty lines of a paste, a vpn4tv:// line replaced by what it wraps.
    static func lines(of raw: String) -> [String] {
        func split(_ text: String) -> [String] {
            text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        return split(raw).flatMap { line in
            ProxyParser.decodeVpn4tvLink(line).map(split) ?? [line]
        }
        // A key page (VPN Generator's): its link is the key's address, or its servers if it has no more.
        .flatMap(KeyPage.unfold)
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
            .flatMap(KeyPage.unfold).map(InfraAnchor.canonical)
        guard !entries.isEmpty else {
            throw NSError(domain: "ManualImporter", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: String(localized: "Paste a key or a link to it")])
        }

        // VPN4TV: the same subscription again (onboarding once more, the link
        // pasted twice): update the profile that has it, keeping its name.
        if entries.count == 1, isURL(entries[0]),
           let existing = try await ProfileManager.listRemote().first(where: { $0.remoteURL.map(InfraAnchor.canonical) == entries[0] })
        {
            if existing.remoteURL != entries[0] {
                existing.remoteURL = entries[0]
                try await ProfileManager.update(existing)
            }
            try await SubscriptionUpdater.update(existing, attempts: attempts, onAttempt: onAttempt)
            if let id = existing.id {
                await SharedPreferences.selectedProfileID.set(id)
            }
            // Not a new key, but what the person asked for is done all the same.
            await KeyArrivals.shared.came()
            return Imported(name: existing.name, profileID: existing.id, existing: true)
        }

        let headers = await HwidService.deviceHeaders()
        var combined = ""
        var remoteURL: String?
        var fetchedFirst: SubscriptionFetchResult?
        for entry in entries {
            if isURL(entry) {
                let fetched = try await SubscriptionInfo.fetch(entry, headers: headers, attempts: attempts, onAttempt: onAttempt, adding: true)
                // In base64 it would be lost beside the server links the bot may send with it.
                combined += ProxyParser.plainList(fetched.content) + "\n"
                if remoteURL == nil {
                    remoteURL = entry
                    fetchedFirst = fetched
                }
            } else {
                combined += entry + "\n"
            }
        }

        let parsed = ProxyParser.parseSubscription(combined)
        try requireProxies(parsed)
        // VPN4TV: checked by the core, and without the server it refuses, if
        // there is one: it used to keep the whole key out (OutboundSkip).
        let made = try OutboundSkip.generate(parsed)
        let generated = made.config
        let proxies = made.proxies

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
            LeftOutServers.note(made.leftOut.map(\.tag), profileID: id)
            await SharedPreferences.selectedProfileID.set(id)
        }
        return Imported(name: name, profileID: profile.id, existing: false)
    }

    private static func isURL(_ entry: String) -> Bool {
        let lower = entry.lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://") || KeyPage.read(entry) != nil
    }

    /// Of a key page the host its subscription is at: the page's own is a store of files, or none.
    private static func host(of link: String) -> String {
        let link = KeyPage.read(link)?.subscription ?? link
        return URL(string: link)?.host ?? link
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
                          userInfo: [NSLocalizedDescriptionKey: String(localized: "No servers found in the key.")])
        }
    }
}
