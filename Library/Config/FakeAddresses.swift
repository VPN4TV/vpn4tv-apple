import Foundation

/// VPN4TV: the made-up addresses of FakeDNS outlive the config that gave them
/// out: the system's DNS cache keeps an answer for ten minutes, apps keep it
/// longer. After a reload to a config without FakeDNS (the setting switched
/// off, a key made only of bridges chosen) every such name was dead until it
/// was asked anew: the connection to 198.18.0.14 went on to a server that knows
/// no such address. A port of bg/FakeAddresses from the Android client, where
/// it was found.
///
/// So a config that follows one with FakeDNS keeps its "fakeip" server, without
/// a rule that would ask it: the core still turns an address given out before
/// into its name, which the cache file remembers. Nothing else changes. The
/// server is taken over as it was: with other ranges the core forgets the names.
///
/// Not thread-safe: the extension starts and reloads one at a time.
final class FakeAddresses {
    /// How long after the last config with FakeDNS the next one keeps the server.
    static let kept: TimeInterval = 60 * 60

    private var server: [String: Any]?
    private var givingOut = false
    private var lastGivenOut: TimeInterval = 0

    /// `config` as the core is to get it now; `now` in seconds of a clock that only goes on.
    func forStart(_ config: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> String {
        if givingOut { lastGivenOut = now }
        let asked = Self.serverAsked(config)
        givingOut = asked != nil
        if let asked {
            server = asked
            return config
        }
        guard let server, now - lastGivenOut <= Self.kept else { return config }
        return Self.keepKnown(config, server)
    }

    /// The "fakeip" server the config's rules send questions to; nil when the
    /// config gives no made-up addresses out.
    static func serverAsked(_ config: String) -> [String: Any]? {
        guard let dns = JSON.object(config)?["dns"] as? [String: Any] else { return nil }
        let asked = Set((dns.objArr("rules") ?? []).map { $0.str("server") })
        return dns.objArr("servers")?.first { $0.str("type") == "fakeip" && asked.contains($0.str("tag")) }
    }

    /// Only a config of ours with a tunnel; another provider's stays as it is.
    private static func keepKnown(_ config: String, _ known: [String: Any]) -> String {
        guard var root = JSON.object(config), var dns = root["dns"] as? [String: Any],
              var servers = dns.objArr("servers"), servers.contains(where: { $0.str("tag") == "dns-remote" }),
              !servers.contains(where: { $0.str("type") == "fakeip" || $0.str("tag") == known.str("tag") }),
              root.objArr("inbounds")?.contains(where: { $0.str("type") == "tun" }) == true
        else { return config }
        servers.append(known)
        dns["servers"] = servers
        root["dns"] = dns
        var experimental = root["experimental"] as? [String: Any] ?? [:]
        var cacheFile = experimental["cache_file"] as? [String: Any] ?? [:]
        cacheFile["enabled"] = true
        cacheFile["store_fakeip"] = true
        experimental["cache_file"] = cacheFile
        root["experimental"] = experimental
        return BridgeAuth.serialize(root) ?? config
    }
}
