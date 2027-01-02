import Foundation
import Libbox

// VPN4TV: import a single proxy URI opened via a URL scheme / share sheet
// (vless://, vmess://, ss://, trojan://, hysteria2://, tuic://, wg://, vpn://…:
// as the CFBundleURLTypes of the Info.plists).
// Upstream onOpenURL only understood sing-box:// import links and .bpf files;
// this runs the same ProxyParser + ConfigGenerator path onboarding uses and
// saves a local profile.
public enum ProxyURIImporter {
    /// Schemes we treat as a proxy node/subscription URI.
    public static let schemes: Set<String> = [
        "vless", "vmess", "ss", "shadowsocks", "trojan",
        "hysteria2", "hy2", "hysteria", "tuic",
        "wg", "wireguard", "awg", "vpn", "vpn4tv",
        "tt", "ssconf", "naive+https", "naive+quic",
    ]

    public static func canHandle(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return schemes.contains(scheme)
    }

    /// Parse the URI, generate a sing-box config, and create + select a local
    /// profile. Returns the created profile's name. Throws on parse/gen failure.
    @discardableResult
    public static func importURL(_ url: URL) async throws -> String {
        // vpn4tv:// wraps whatever the user would otherwise paste. Unwrap first:
        // ManualImporter already turns a subscription URL into an updatable
        // profile, which a snapshot here would not be.
        if let unwrapped = ProxyParser.decodeVpn4tvLink(url.absoluteString) {
            return try await ManualImporter.importText(unwrapped)
        }
        let parsed = ProxyParser.parseSubscription(url.absoluteString)
        guard !parsed.isEmpty else {
            throw NSError(domain: "ProxyURIImporter", code: -2,
                          userInfo: [NSLocalizedDescriptionKey: String(localized: "No servers found in the key.")])
        }
        // VPN4TV: checked by the core, and without the server it refuses, if
        // there is one (OutboundSkip).
        let made = try OutboundSkip.generate(parsed)
        let generated = made.config
        let proxies = made.proxies

        let baseName = proxies.first?.tag.isEmpty == false ? proxies.first!.tag : (url.host ?? "Imported")
        let name = try await ProfileManager.uniqueName(baseName)
        let nextID = try await ProfileManager.nextID()
        let relPath = "configs/config_\(nextID).json"
        try await BlockingIO.run {
            let dir = FilePath.sharedDirectory.appendingPathComponent("configs", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let absPath = FilePath.sharedDirectory.appendingPathComponent(relPath).path
            try ConfigGenerator.writeAll(configPath: absPath, generated)
        }
        let profile = Profile(name: name, type: .local, path: relPath)
        try await ProfileManager.create(profile)
        if let id = profile.id {
            LeftOutServers.note(made.leftOut.map(\.tag), profileID: id)
            await SharedPreferences.selectedProfileID.set(id)
        }
        return name
    }
}
