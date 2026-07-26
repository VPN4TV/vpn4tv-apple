import Foundation

// VPN4TV: Swift port of the sing-box config transforms from BoxService.kt
// (injectProbedDns / injectResolvedHosts / stripFakeDns). Applied APP-SIDE in
// ExtensionProfile.prepareStartOptions — where network exists before the tunnel
// — so the NE receives an already-rewritten config. Each step is best-effort:
// on any failure the config passes through unchanged.
public enum ConfigTransforms {

    /// Rewrite dns-remote/dns-direct servers to the probed DoH/UDP winner.
    /// Mirrors BoxService.injectProbedDns.
    public static func injectProbedDns(_ jsonText: String, _ probed: DnsProber.DnsResult) -> String {
        guard var root = JSON.object(jsonText),
              var dns = root["dns"] as? [String: Any],
              var servers = dns["servers"] as? [[String: Any]] else { return jsonText }

        for i in servers.indices {
            switch servers[i].str("tag") {
            case "dns-remote":
                if probed.dohWorks {
                    servers[i]["type"] = "https"
                    servers[i]["server"] = DnsProber.dohServer(probed)
                } else {
                    servers[i]["type"] = "udp"
                    servers[i]["server"] = probed.udpServer
                }
            case "dns-direct":
                if let dohIp = DnsProber.dohCapableIp(probed) {
                    servers[i]["type"] = "https"
                    servers[i]["server"] = dohIp
                    servers[i]["path"] = "/dns-query"
                } else {
                    servers[i]["type"] = "udp"
                    servers[i]["server"] = probed.udpServer
                }
            default: break
            }
        }
        dns["servers"] = servers
        root["dns"] = dns
        return JSON.string(root)
    }

    /// Resolve every outbound server hostname via the DoH chain and pin the
    /// results as a `hosts` DNS server + a first-priority rule. sing-box still
    /// has no DNS-server failover, so this fallback chain is the highest-value
    /// resilience step. Mirrors BoxService.injectResolvedHosts + preResolveHosts.
    public static func injectResolvedHosts(_ jsonText: String) async -> String {
        guard var root = JSON.object(jsonText),
              var dns = root["dns"] as? [String: Any],
              let outbounds = root["outbounds"] as? [[String: Any]] else { return jsonText }

        var hosts: [String] = []
        for ob in outbounds {
            let server = ob.str("server")
            if server.isEmpty || server.contains(":") || server == "localhost" { continue }
            if server.range(of: "^\\d+\\.\\d+\\.\\d+\\.\\d+$", options: .regularExpression) != nil { continue }
            hosts.append(server)
        }
        let uniqueHosts = Array(Set(hosts))
        guard !uniqueHosts.isEmpty else { return jsonText }

        var resolved: [String: [String]] = [:]
        for host in uniqueHosts {
            let ips = await DoHResolver.resolveAll(host)
            if !ips.isEmpty { resolved[host] = ips }
        }
        guard !resolved.isEmpty else { return jsonText }

        var servers = dns["servers"] as? [[String: Any]] ?? []
        servers.append(["type": "hosts", "tag": "dns-hosts", "predefined": resolved])
        dns["servers"] = servers

        // Hosts rule must be first (wins over the fakeip rule).
        let hostsRule: [String: Any] = ["domain": Array(resolved.keys), "server": "dns-hosts"]
        let oldRules = dns["rules"] as? [[String: Any]] ?? []
        dns["rules"] = [hostsRule] + oldRules

        root["dns"] = dns
        return JSON.string(root)
    }

    /// Remove the fakeip server, its rules, the HTTPS/SVCB reject rule, and
    /// cache_file — for when the user disables FakeDNS. Mirrors BoxService.stripFakeDns.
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
        if var experimental = root["experimental"] as? [String: Any] {
            experimental.removeValue(forKey: "cache_file")
            if experimental.isEmpty { root.removeValue(forKey: "experimental") } else { root["experimental"] = experimental }
        }
        return JSON.string(root)
    }
}
