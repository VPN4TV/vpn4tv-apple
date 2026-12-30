import Foundation

// VPN4TV: Swift port of the sing-box config transforms from BoxService.kt
// (injectProbedDns / injectResolvedHosts / stripFakeDns). Applied APP-SIDE in
// ExtensionProfile.prepareStartOptions — where network exists before the tunnel
// — so the NE receives an already-rewritten config. Each step is best-effort:
// on any failure the config passes through unchanged.
public enum ConfigTransforms {

    /// Rewrite dns-remote/dns-direct servers to the probed DoH/UDP winner.
    /// Mirrors BoxService.injectProbedDns.
    /// VPN4TV: each only to a server that passed the probe (DnsProber.remoteServer,
    /// directServer); one with nothing to go by keeps what the generator wrote, so
    /// a probe that found nothing no longer turns dns-remote into plain DNS (which
    /// a profile with no UDP proxy cannot carry). Nil: the config as it is.
    public static func injectProbedDns(_ jsonText: String, _ probed: DnsProber.DnsResult?) -> String {
        guard let probed,
              var root = JSON.object(jsonText),
              var dns = root["dns"] as? [String: Any],
              var servers = dns["servers"] as? [[String: Any]] else { return jsonText }

        for i in servers.indices {
            switch servers[i].str("tag") {
            case "dns-remote":
                if let server = DnsProber.remoteServer(probed) {
                    servers[i]["type"] = "https"
                    servers[i]["server"] = server
                }
            case "dns-direct":
                if let direct = DnsProber.directServer(probed) {
                    servers[i]["type"] = direct.type
                    servers[i]["server"] = direct.server
                    if direct.type == "https" {
                        servers[i]["path"] = "/dns-query"
                    } else {
                        servers[i].removeValue(forKey: "path")
                    }
                }
            default: break
            }
        }
        dns["servers"] = servers
        root["dns"] = dns
        return JSON.string(root)
    }

    /// VPN4TV: the outbound server hostnames, for DoHResolver.preResolve.
    public static func serverHosts(_ jsonText: String) -> [String] {
        guard let root = JSON.object(jsonText), let outbounds = root["outbounds"] as? [[String: Any]] else { return [] }
        var hosts: [String] = []
        for ob in outbounds {
            let server = ob.str("server")
            if server.isEmpty || server.contains(":") || server == "localhost" { continue }
            if server.range(of: "^\\d+\\.\\d+\\.\\d+\\.\\d+$", options: .regularExpression) != nil { continue }
            hosts.append(server)
        }
        return Array(Set(hosts))
    }

    /// Pin the outbound server hostnames resolved via the DoH chain
    /// (DoHResolver.preResolve, serverHosts) as a `hosts` DNS server + a
    /// first-priority rule. sing-box still has no DNS-server failover, so this
    /// fallback chain is the highest-value resilience step. Mirrors
    /// BoxService.injectResolvedHosts + preResolveHosts.
    /// VPN4TV: the pinned outbounds also get domain_resolver dns-hosts. The rule
    /// alone only answered apps: route.default_domain_resolver (dns-direct) goes
    /// to its server directly and skips the DNS rules (core dialer.go, dns
    /// router Lookup), so the outbounds never dialed the pins, and with dns-direct
    /// blocked every server addressed by name failed. An outbound's own
    /// domain_resolver wins over the default one; the hostname stays in server
    /// for SNI and Host.
    public static func injectResolvedHosts(_ jsonText: String, _ resolved: [String: [String]]) -> String {
        guard !resolved.isEmpty,
              var root = JSON.object(jsonText),
              var dns = root["dns"] as? [String: Any],
              var outbounds = root["outbounds"] as? [[String: Any]] else { return jsonText }

        var servers = dns["servers"] as? [[String: Any]] ?? []
        servers.append(["type": "hosts", "tag": "dns-hosts", "predefined": resolved])
        dns["servers"] = servers

        // Hosts rule must be first (wins over the fakeip rule).
        let hostsRule: [String: Any] = ["domain": Array(resolved.keys), "server": "dns-hosts"]
        let oldRules = dns["rules"] as? [[String: Any]] ?? []
        dns["rules"] = [hostsRule] + oldRules

        for i in outbounds.indices where resolved[outbounds[i].str("server")] != nil {
            outbounds[i]["domain_resolver"] = "dns-hosts"
        }
        root["outbounds"] = outbounds
        root["dns"] = dns
        return JSON.string(root)
    }

    /// Insert a route rule sending private destinations (RFC1918, link-local,
    /// ULA, multicast) to "direct", so LAN traffic stays on the local network:
    /// Chromecast, NAS, router admin, printers keep working with the VPN on.
    /// The FakeDNS ranges are carved out: fc00::/18 lies inside ULA, and an app
    /// may still hold a fake address from an earlier session after FakeDNS was
    /// turned off. Sent direct it can only fail on the LAN; through the proxy
    /// the server recovers the domain from the request. Placed after the
    /// leading sniff and hijack-dns rules so DNS still goes through the tunnel.
    /// Idempotent: a config that already has an ip_is_private rule (plain or
    /// inside a logical rule) is returned unchanged. Mirrors
    /// BoxService.injectBypassLanRule.
    public static func injectBypassLanRule(_ jsonText: String) -> String {
        guard var root = JSON.object(jsonText), var route = root["route"] as? [String: Any],
              let oldRules = route["rules"] as? [[String: Any]] else { return jsonText }
        func isPrivateRule(_ rule: [String: Any]) -> Bool {
            (rule["ip_is_private"] as? Bool ?? false)
                || ((rule["rules"] as? [[String: Any]])?.contains(where: isPrivateRule) ?? false)
        }
        if oldRules.contains(where: isPrivateRule) { return jsonText }

        let bypassRule: [String: Any] = [
            "type": "logical", "mode": "and",
            "rules": [
                ["ip_is_private": true],
                ["ip_cidr": [ConfigGenerator.fakeIPInet4Range, ConfigGenerator.fakeIPInet6Range], "invert": true],
            ],
            "action": "route", "outbound": "direct",
        ]
        // [leading sniff/hijack-dns prelude] + [bypass] + [rest]: the prelude sets
        // up state for later matching, and the bypass must come before any rule
        // that could route LAN traffic through a proxy.
        var rebuilt: [[String: Any]] = []
        var placed = false
        for rule in oldRules {
            if !placed, rule.str("action") != "sniff", rule.str("action") != "hijack-dns" {
                rebuilt.append(bypassRule)
                placed = true
            }
            rebuilt.append(rule)
        }
        if !placed { rebuilt.append(bypassRule) }
        route["rules"] = rebuilt
        root["route"] = route
        return JSON.string(root)
    }

    /// VPN4TV: the device sets its clock past the tunnel, in every profile: NTP
    /// (UDP 123) goes direct, ahead of any rule that sends UDP elsewhere, refuses
    /// it or resolves its names through the tunnel, and the names of time servers
    /// are asked of dns-direct, ahead of FakeDNS. A TV that comes up after a power
    /// cut with an old date and connects by itself asked for the time through the
    /// tunnel, where by such a clock nothing could answer it: a server that carries
    /// TCP only refuses UDP, and for any other the name went over DoH, whose
    /// certificate is "not yet valid". The clock stayed wrong and nothing opened
    /// until the VPN was switched off (an Android TV, report HMFVY8, 2026-12-30).
    /// Nothing in these requests is the user's. A config without "direct" and
    /// dns-direct (a foreign one, imported as is) is returned unchanged. Mirrors
    /// DeviceTime.applyTo.
    public static func timePastTunnel(_ jsonText: String) -> String {
        func has(_ list: Any?, _ tag: String) -> Bool {
            (list as? [[String: Any]])?.contains { $0.str("tag") == tag } ?? false
        }
        guard var root = JSON.object(jsonText),
              var dns = root["dns"] as? [String: Any], var route = root["route"] as? [String: Any],
              has(root["outbounds"], "direct"), has(dns["servers"], "dns-direct")
        else { return jsonText }

        var routeRules = route["rules"] as? [[String: Any]] ?? []
        if !routeRules.contains(where: isTimeRule) {
            // Right after the sniff and hijack-dns that open the list.
            let at = routeRules.firstIndex { !["sniff", "hijack-dns"].contains($0.str("action")) } ?? routeRules.endIndex
            routeRules.insert(["network": "udp", "port": 123, "action": "route", "outbound": "direct"], at: at)
            route["rules"] = routeRules
            root["route"] = route
        }

        var dnsRules = dns["rules"] as? [[String: Any]] ?? []
        // Behind the rules for the proxies' own names, ahead of everything that answers apps.
        let at = dnsRules.firstIndex { $0["outbound"] == nil && $0.str("server") != "dns-hosts" } ?? dnsRules.endIndex
        dnsRules.insert(["domain": timeServers, "domain_suffix": ["ntp.org"], "server": "dns-direct"], at: at)
        dns["rules"] = dnsRules
        root["dns"] = dns
        return JSON.string(root)
    }

    /// What Apple's systems ask, and the usual ones of apps.
    static let timeServers = ["time.apple.com", "time-ios.apple.com", "time-macos.apple.com", "time.google.com"]

    private static func isTimeRule(_ rule: [String: Any]) -> Bool {
        rule.str("network") == "udp" && rule["port"] as? Int == 123 && rule.str("outbound") == "direct"
    }

    /// VPN4TV: the cache file in every config of ours, whichever generator
    /// wrote it: the core keeps the server picked in "select" there, so the
    /// pick survives a reconnect and every reload (ConfigGenerator.generateFull).
    /// Configs saved before had it only with FakeDNS. One with a cache_file of
    /// its own, or not of our shape (no "select" selector), is left as it is.
    public static func ensureCacheFile(_ jsonText: String) -> String {
        guard var root = JSON.object(jsonText),
              let outbounds = root["outbounds"] as? [[String: Any]],
              outbounds.contains(where: { $0.str("type") == "selector" && $0.str("tag") == "select" })
        else { return jsonText }
        var experimental = root["experimental"] as? [String: Any] ?? [:]
        if experimental["cache_file"] != nil { return jsonText }
        experimental["cache_file"] = ["enabled": true]
        root["experimental"] = experimental
        return JSON.string(root)
    }

    /// VPN4TV: the tun inbound without "stack": "mixed", which configs saved
    /// before the generator stopped writing it still pin. With no stack sing-tun
    /// picks mixed by itself, so nothing changes, except under includeAllNetworks
    /// (Settings > Packet Tunnel): a pinned mixed fails every start there, an
    /// empty stack is gvisor. Any other stack a config names stays.
    public static func dropMixedStack(_ jsonText: String) -> String {
        guard var root = JSON.object(jsonText),
              var inbounds = root["inbounds"] as? [[String: Any]],
              inbounds.contains(where: { $0.str("type") == "tun" && $0.str("stack") == "mixed" })
        else { return jsonText }
        for i in inbounds.indices where inbounds[i].str("type") == "tun" && inbounds[i].str("stack") == "mixed" {
            inbounds[i].removeValue(forKey: "stack")
        }
        root["inbounds"] = inbounds
        return JSON.string(root)
    }

    /// Remove the fakeip server, its rules, the HTTPS/SVCB reject rule, and
    /// the fake addresses from the cache file — for when the user disables
    /// FakeDNS. Mirrors BoxService.stripFakeDns. VPN4TV: the cache file itself
    /// stays: it keeps the server choice.
    public static func stripFakeDns(_ jsonText: String) -> String {
        guard var root = JSON.object(jsonText), var dns = root["dns"] as? [String: Any] else { return jsonText }
        if var servers = dns["servers"] as? [[String: Any]] {
            servers.removeAll { $0.str("tag") == "dns-fakeip" }
            dns["servers"] = servers
        }
        if var rules = dns["rules"] as? [[String: Any]] {
            rules.removeAll { rule in
                if rule.str("server") == "dns-fakeip" { return true }
                let qt = Set((rule["query_type"] as? [Any])?.compactMap { $0 as? String } ?? [])
                return rule.str("action") == "reject" && qt == ["HTTPS", "SVCB"]
            }
            dns["rules"] = rules
        }
        root["dns"] = dns
        if var experimental = root["experimental"] as? [String: Any],
           var cacheFile = experimental["cache_file"] as? [String: Any]
        {
            cacheFile.removeValue(forKey: "store_fakeip")
            experimental["cache_file"] = cacheFile
            root["experimental"] = experimental
        }
        return JSON.string(root)
    }
}
