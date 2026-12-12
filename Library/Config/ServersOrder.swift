import CryptoKit
import Foundation

// VPN4TV: a refreshed subscription that lists the same servers in another
// order, as Android's SubscriptionUpdater.store.
//
// Our server ranks the keys of long subscriptions every few hours. The files
// follow the order of the keys (the lists of the groups, the port of each
// bridge), so such a refresh gave other files, and files that differ from the
// stored ones reload the running tunnel: every connection dropped for nothing
// (2026-12-12). While the profile's tunnel runs, a refresh that only changes
// the order leaves the files alone; the new order is written by the next
// refresh that finds the tunnel down or brings a real change.
//
// The order alone is told apart by a record next to the config: the mark of
// the files the last refresh wrote, so that files anything else rewrote since
// are never taken for them, and the mark of the servers in them.
public enum ServersOrder {
    /// What `store` did with the files of a refreshed subscription.
    public struct Stored: Equatable, Sendable {
        /// The files were written: they differ from the stored ones.
        public let changed: Bool
        /// The same servers in another order, and the tunnel runs: the files
        /// were left as they are.
        public let reordered: Bool
    }

    /// Next to a profile's config: what the last refresh wrote there and which
    /// servers those were.
    public static func recordPath(_ configPath: String) -> String {
        configPath + ".servers"
    }

    /// One mark for a set of servers, whatever order the subscription lists
    /// them in: the mark of the files generated from the same servers put in
    /// an order of their own. Two subscriptions with the same mark differ in
    /// order only; anything else that reaches the files (a server's settings,
    /// a setting of the app, a generator of another version) changes the mark
    /// too.
    public static func serversMark(_ proxies: [ProxyConfig]) throws -> String {
        let ordered = proxies
            .map { (key: orderKey($0), proxy: $0) }
            .sorted { $0.key < $1.key }
            .map(\.proxy)
        return try mark(ConfigGenerator.generateFull(ordered))
    }

    /// Everything a subscription says about one server.
    private static func orderKey(_ proxy: ProxyConfig) -> String {
        func json(_ value: [String: Any]?) -> String {
            guard let value else { return "\u{2}" }
            return JSON.string(value)
        }
        return [
            proxy.type, proxy.tag, proxy.server, String(proxy.serverPort), json(proxy.outbound), json(proxy.xrayOutbound),
            proxy.outlineUrl ?? "\u{2}", proxy.outlineDynamicUrl ?? "\u{2}", proxy.awgIni ?? "\u{2}",
            proxy.olcrtcUrl ?? "\u{2}", proxy.ttUrl ?? "\u{2}",
        ].joined(separator: "\u{1}")
    }

    /// The mark of generated files: the same for a result and for the files it
    /// was written to (`filesMark`).
    static func mark(_ result: GeneratedConfig) -> String {
        var hash = SHA256()
        for part in [result.singbox, result.xrayJSON, result.outlineJSON, result.wireproxyJSON, result.olcrtcJSON, result.ttJSON] {
            let bytes = part.map { Data($0.utf8) }
            hash.update(data: Data("\(bytes?.count ?? -1):".utf8))
            if let bytes { hash.update(data: bytes) }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// `mark` of the files at configPath as they are now; nil without a config there.
    static func filesMark(configPath: String) -> String? {
        guard let singbox = try? String(contentsOfFile: configPath, encoding: .utf8) else { return nil }
        let old = ConfigGenerator.readSidecars(configPath: configPath)
        return mark(GeneratedConfig(
            singbox: singbox, xrayJSON: old.xray, outlineJSON: old.outline, wireproxyJSON: old.wireproxy,
            olcrtcJSON: old.olcrtc, ttJSON: old.tt
        ))
    }

    private static func record(files: String, servers: String) -> String {
        "\(files)\n\(servers)\n"
    }

    /// Put the generated files at configPath, unless they are the stored ones,
    /// or the stored ones hold the same servers in another order and `running`
    /// says the profile's tunnel is up or on its way up.
    public static func store(_ generated: GeneratedConfig, servers: String, configPath: String, running: Bool) throws -> Stored {
        let oldConfig = try? String(contentsOfFile: configPath, encoding: .utf8)
        let old = ConfigGenerator.readSidecars(configPath: configPath)
        let differs = oldConfig != generated.singbox
            || old.xray != generated.xrayJSON || old.outline != generated.outlineJSON
            || old.wireproxy != generated.wireproxyJSON || old.olcrtc != generated.olcrtcJSON
            || old.tt != generated.ttJSON
        let kept = try? String(contentsOfFile: recordPath(configPath), encoding: .utf8)
        let now = record(files: mark(generated), servers: servers)
        if !differs {
            // Files from before this record existed, or written by something
            // else: the next refresh knows them.
            if kept != now {
                try? now.write(toFile: recordPath(configPath), atomically: true, encoding: .utf8)
            }
            return Stored(changed: false, reordered: false)
        }
        if running, let kept, let files = filesMark(configPath: configPath), kept == record(files: files, servers: servers) {
            return Stored(changed: false, reordered: true)
        }
        try ConfigGenerator.writeAll(configPath: configPath, generated)
        try? now.write(toFile: recordPath(configPath), atomically: true, encoding: .utf8)
        return Stored(changed: true, reordered: false)
    }
}
