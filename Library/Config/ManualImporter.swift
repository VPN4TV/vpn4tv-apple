import Foundation
import Libbox

// VPN4TV: import a pasted key/subscription (text field on iOS/macOS, or the
// LAN web form on tvOS). Accepts either a subscription URL (http/https → a
// remote profile that auto-updates) or inline proxy URIs / configs (→ a local
// profile). Shared by PasteImportView and LanImportServer.
public enum ManualImporter {
    /// Returns the created profile name. Throws on empty/invalid input.
    @discardableResult
    public static func importText(_ raw: String) async throws -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw NSError(domain: "ManualImporter", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: String(localized: "Paste a key or subscription link")])
        }

        // Single http(s) line → treat as a remote subscription (auto-updating).
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if lines.count == 1, let url = lines.first,
           url.hasPrefix("http://") || url.hasPrefix("https://")
        {
            return try await importRemote(url)
        }
        return try await importInline(text)
    }

    private static func importRemote(_ url: String) async throws -> String {
        let fetched = try await SubscriptionInfo.fetch(url, headers: await HwidService.deviceHeaders())
        let proxies = ProxyParser.parseSubscription(fetched.content)
        try requireProxies(proxies)
        let generated = try ConfigGenerator.generateFull(proxies)
        try check(generated.singbox)
        let baseName = fetched.title ?? (URL(string: url)?.host ?? "VPN4TV Subscription")
        let name = try await ProfileManager.uniqueName(baseName)
        let relPath = try await writeConfig(generated)
        let profile = Profile(
            name: name, type: .remote, path: relPath, remoteURL: url,
            autoUpdate: true, autoUpdateInterval: Int32(max(60, (fetched.updateIntervalHours ?? 0) * 60)),
            lastUpdated: Date()
        )
        try await ProfileManager.create(profile)
        if let id = profile.id {
            await SubscriptionInfo.persist(fetched.userInfo, profileID: id)
            await SubscriptionInfo.persistRuDirect(fetched.ruDirect, profileID: id)
            await SharedPreferences.selectedProfileID.set(id)
        }
        return name
    }

    private static func importInline(_ content: String) async throws -> String {
        let proxies = ProxyParser.parseSubscription(content)
        try requireProxies(proxies)
        let generated = try ConfigGenerator.generateFull(proxies)
        try check(generated.singbox)
        let baseName = proxies.first.map { $0.tag.isEmpty ? "Imported" : $0.tag } ?? "Imported"
        let name = try await ProfileManager.uniqueName(baseName)
        let relPath = try await writeConfig(generated)
        let profile = Profile(name: name, type: .local, path: relPath)
        try await ProfileManager.create(profile)
        if let id = profile.id { await SharedPreferences.selectedProfileID.set(id) }
        return name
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
