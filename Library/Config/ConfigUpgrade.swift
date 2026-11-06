import Foundation

/// VPN4TV: brings a saved config to the shape ConfigGenerator writes since the
/// bridges carry UDP. Port of ConfigUpgrade.kt (Android 5.4.x), without the
/// TrustTunnel steps (no TrustTunnel on Apple yet). A config is generated at
/// import or refresh and stays on disk, and local profiles (pasted keys, LAN
/// import) are never regenerated, so without this their UDP and DNS would keep
/// going around the tunnel. SavedConfigUpgrade runs it over every profile once,
/// when the build changes.
///
/// What changes, as the new generator has it:
///  1. the rule {network: udp, outbound: direct} goes;
///  2. the socks outbounds to the Outline and AmneziaWG bridges carry UDP over
///     TCP (no network limit, udp_over_tcp v2);
///  3. dns-remote goes through "select", asked over TCP (udp → tcp, quic → tls,
///     h3 → https) since the config can pick a bridge;
///  4. where no proxy carries UDP even then (olcRTC only), {network: udp,
///     action: reject} is the last rule, with NTP direct just ahead of it; where
///     one does, such a refusal goes, and so does that NTP rule;
///  6. the socks outbounds to the xray bridge become vless outbounds to it, and
///     the SOCKS5 inbounds of the xray sidecar VLESS ones: UDP rides inside the
///     TCP connection as XUDP. The sidecar comes back in Result.xray.
/// FakeDNS and the DNS strategy stay as they are.
///
/// Only configs ConfigGenerator wrote are touched: our groups, DNS servers and
/// route, and at least one outbound to the bridge host on a port a sidecar next
/// to the config serves. A foreign sing-box config comes back unchanged.
/// Idempotent: an upgraded or newly generated config gives no changes.
enum ConfigUpgrade {
    private static let select = "select"
    private static let direct = "direct"
    private static let oldXrayInboundPrefix = "socks-in-"

    struct Sidecars {
        var xray: String?
        var outline: String?
        var wireproxy: String?
        var olcrtc: String?
    }

    /// json: the config to write back, nil when it does not change. xray: the xray
    /// sidecar to write back, nil when it does not change. changes: what changed,
    /// for the log. skipped: why the config was left alone, nil when ours.
    struct Result {
        var json: String?
        var changes: [String]
        var skipped: String?
        var xray: String?
    }

    static func upgrade(_ text: String, _ sidecars: Sidecars) -> Result {
        guard var root = JSON.object(text) else { return Result(json: nil, changes: [], skipped: "not a JSON object", xray: nil) }
        if let reason = notOursReason(root) { return Result(json: nil, changes: [], skipped: "not ours: \(reason)", xray: nil) }

        let udpPorts = endpointPorts(sidecars.outline).union(endpointPorts(sidecars.wireproxy))
        let xrayPorts = self.xrayPorts(sidecars.xray)
        let bridgePorts = udpPorts.union(xrayPorts).union(endpointPorts(sidecars.olcrtc))
        var outbounds = root["outbounds"] as? [[String: Any]] ?? []
        func isBridge(_ outbound: [String: Any]) -> Bool {
            ConfigGenerator.isBridgeOutbound(outbound) && (isSocks(outbound) ? bridgePorts : xrayPorts).contains(port(outbound))
        }
        guard outbounds.contains(where: isBridge) else {
            return Result(json: nil, changes: [], skipped: "no bridge outbound its sidecars serve", xray: nil)
        }
        var changes: [String] = []

        // 6a. xray: the vless outbound in place of the socks one. First, so the
        // loop below, over socks outbounds, never takes it for another bridge.
        for i in outbounds.indices where isBridge(outbounds[i]) && isSocks(outbounds[i]) && xrayPorts.contains(port(outbounds[i])) {
            let tag = outbounds[i].str("tag")
            outbounds[i] = ConfigGenerator.xrayBridgeOutbound(tag: tag, port: port(outbounds[i]))
            changes.append("\(tag): VLESS to the xray bridge, UDP as XUDP")
        }

        // 2. Outline and AmneziaWG carry UDP over TCP.
        for i in outbounds.indices where isBridge(outbounds[i]) && isSocks(outbounds[i])
            && udpPorts.contains(port(outbounds[i])) && !hasUdpOverTcp(outbounds[i])
        {
            outbounds[i]["network"] = nil
            outbounds[i]["udp_over_tcp"] = ["enabled": true, "version": 2]
            changes.append("\(outbounds[i].str("tag")): UDP over TCP")
        }
        root["outbounds"] = outbounds

        // 1. No UDP around the tunnel.
        var route = root["route"] as? [String: Any] ?? [:]
        var rules = route["rules"] as? [[String: Any]] ?? []
        let before = rules.count
        rules.removeAll(where: isUdpDirect)
        if rules.count != before { changes.append("rule {udp → direct} removed") }

        // 3. Remote DNS through the tunnel, over TCP where a bridge can be picked.
        var dns = root["dns"] as? [String: Any] ?? [:]
        var servers = dns["servers"] as? [[String: Any]] ?? []
        if let at = servers.firstIndex(where: { $0.str("tag") == "dns-remote" }) {
            if servers[at].str("detour") != select {
                servers[at]["detour"] = select
                changes.append("dns-remote through \(select)")
            }
            if ConfigGenerator.dnsOverTcp(root) {
                let type = servers[at].str("type")
                let tcp = ConfigGenerator.tcpDnsType(type)
                if tcp != type {
                    servers[at]["type"] = tcp
                    changes.append("dns-remote \(type) → \(tcp)")
                }
            }
        }
        dns["servers"] = servers
        root["dns"] = dns

        // 4. No proxy carries UDP: refuse it, last, with NTP direct just ahead of
        // the refusal. One does: neither.
        if !outbounds.contains(where: ConfigGenerator.carriesUdp) {
            if let at = rules.firstIndex(where: isUdpReject) {
                if at != rules.count - 1 {
                    rules.append(rules.remove(at: at))
                    changes.append("UDP refusal moved last")
                }
            } else {
                rules.append(["network": "udp", "action": "reject"])
                changes.append("UDP refused (no proxy carries it)")
            }
            if !rules.contains(where: isNtpDirect) {
                rules.insert(["network": "udp", "port": 123, "action": "route", "outbound": direct], at: rules.count - 1)
                changes.append("NTP direct ahead of the UDP refusal")
            }
        } else {
            let count = rules.count
            rules.removeAll { isUdpReject($0) || isNtpDirect($0) }
            if rules.count != count { changes.append("UDP refusal and its NTP rule removed (a proxy carries UDP)") }
        }
        route["rules"] = rules
        root["route"] = route

        // 6b. The xray sidecar: VLESS inbounds in place of SOCKS5 ones, once an
        // outbound of this config reaches it by VLESS (6a, or written so).
        let xray = outbounds.contains { isBridge($0) && !isSocks($0) } ? upgradeXraySidecar(sidecars.xray) : nil
        let configChanged = !changes.isEmpty
        if xray != nil { changes.append("xray bridge: VLESS inbounds") }
        if changes.isEmpty { return Result(json: nil, changes: [], skipped: nil, xray: nil) }
        return Result(json: configChanged ? JSON.string(root) : nil, changes: changes, skipped: nil, xray: xray)
    }

    /// The xray sidecar with VLESS inbounds in place of its SOCKS5 ones, as
    /// XrayConfigGenerator writes them (the placeholder client id, filled in by
    /// BridgeAuth at start). "socks-in-N" becomes "vless-in-N" in the inbounds and
    /// in the routing rules. Nil when it has no SOCKS5 inbound.
    static func upgradeXraySidecar(_ text: String?) -> String? {
        guard let text, var root = JSON.object(text), var inbounds = root["inbounds"] as? [[String: Any]] else { return nil }
        var tags = Set(inbounds.map { $0.str("tag") })
        var renamed: [String: String] = [:]
        var changed = false
        for i in inbounds.indices where inbounds[i].str("protocol") == "socks" {
            inbounds[i]["protocol"] = "vless"
            inbounds[i]["settings"] = ["clients": [["id": BridgeAuth.uuidPlaceholder]], "decryption": "none"]
            changed = true
            let tag = inbounds[i].str("tag")
            guard tag.hasPrefix(oldXrayInboundPrefix), let index = Int(tag.dropFirst(oldXrayInboundPrefix.count)) else { continue }
            let newTag = "vless-in-\(index)"
            if tags.contains(newTag) { continue }
            inbounds[i]["tag"] = newTag
            tags.insert(newTag)
            renamed[tag] = newTag
        }
        guard changed else { return nil }
        root["inbounds"] = inbounds
        if var routing = root["routing"] as? [String: Any], var rules = routing["rules"] as? [[String: Any]] {
            for i in rules.indices {
                if let tag = rules[i]["inboundTag"] as? String, let new = renamed[tag] {
                    rules[i]["inboundTag"] = new
                } else if let list = rules[i]["inboundTag"] as? [String] {
                    rules[i]["inboundTag"] = list.map { renamed[$0] ?? $0 }
                }
            }
            routing["rules"] = rules
            root["routing"] = routing
        }
        return JSON.string(root)
    }

    /// Nil when root has ConfigGenerator's frame: the "select" selector and the
    /// "direct" outbound, dns-remote and dns-direct, a route ending in "select".
    static func notOursReason(_ root: [String: Any]) -> String? {
        guard let outbounds = root["outbounds"] as? [[String: Any]] else { return "no outbounds" }
        if !outbounds.contains(where: { $0.str("type") == "selector" && $0.str("tag") == select }) { return "no selector \"\(select)\"" }
        if !outbounds.contains(where: { $0.str("type") == "direct" && $0.str("tag") == direct }) { return "no outbound \"\(direct)\"" }
        guard let servers = (root["dns"] as? [String: Any])?["servers"] as? [[String: Any]] else { return "no dns servers" }
        let tags = servers.map { $0.str("tag") }
        if !tags.contains("dns-remote") || !tags.contains("dns-direct") { return "no dns-remote/dns-direct" }
        guard let route = root["route"] as? [String: Any] else { return "no route" }
        if route.str("final") != select { return "route.final is not \"\(select)\"" }
        return nil
    }

    /// Exactly what the old generator wrote for profiles made only of bridges.
    private static func isUdpDirect(_ rule: [String: Any]) -> Bool {
        rule.count == 2 && rule.str("network") == "udp" && rule.str("outbound") == direct
    }

    private static func isUdpReject(_ rule: [String: Any]) -> Bool {
        rule.count == 2 && rule.str("network") == "udp" && rule.str("action") == "reject"
    }

    private static func isNtpDirect(_ rule: [String: Any]) -> Bool {
        rule.count == 4 && rule.str("network") == "udp" && rule["port"] as? Int == 123
            && rule.str("action") == "route" && rule.str("outbound") == direct
    }

    private static func isSocks(_ outbound: [String: Any]) -> Bool { outbound.str("type") == "socks" }

    private static func hasUdpOverTcp(_ outbound: [String: Any]) -> Bool {
        guard let uot = outbound["udp_over_tcp"] as? [String: Any] else { return false }
        return outbound["network"] == nil && uot["enabled"] as? Bool == true && uot["version"] as? Int == 2
    }

    private static func port(_ outbound: [String: Any]) -> Int { outbound["server_port"] as? Int ?? -1 }

    /// Ports of an outline / wireproxy / olcrtc sidecar: {"endpoints": [{"port": n, …}]}.
    private static func endpointPorts(_ text: String?) -> Set<Int> { ports(text, "endpoints") { _ in true } }

    /// Ports of the xray sidecar: its SOCKS5 (older) or VLESS inbounds.
    private static func xrayPorts(_ text: String?) -> Set<Int> {
        ports(text, "inbounds") { $0.str("protocol") == "socks" || $0.str("protocol") == "vless" }
    }

    private static func ports(_ text: String?, _ key: String, _ filter: ([String: Any]) -> Bool) -> Set<Int> {
        guard let text, let root = JSON.object(text), let array = root[key] as? [[String: Any]] else { return [] }
        return Set(array.filter(filter).compactMap { ($0["port"] as? Int).flatMap { $0 > 0 ? $0 : nil } })
    }
}

/// Runs ConfigUpgrade over the saved profiles once per build, as Android's
/// SavedConfigUpgrade does once per version code. Called when Home appears,
/// before anything reads the configs; a profile that fails is left as it is and
/// the next build tries again.
public enum SavedConfigUpgrade {
    /// True when the selected profile's config changed: a running tunnel then
    /// needs a reload to take it.
    public static func runIfNeeded() async -> Bool {
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        guard await SharedPreferences.savedConfigUpgradeBuild.get() != build else { return false }
        let profiles = (try? await ProfileManager.list()) ?? []
        let selected = await SharedPreferences.selectedProfileID.get()
        var selectedChanged = false
        var failed = false
        for profile in profiles where profile.type != .icloud {
            let configPath = FilePath.sharedDirectory.appendingPathComponent(profile.path).path
            let name = profile.name
            do {
                let changed = try await BlockingIO.run { () throws -> Bool in
                    try !upgradeFile(configPath: configPath, name: name).isEmpty
                }
                if changed, profile.id == selected { selectedChanged = true }
            } catch {
                NSLog("[VPN4TV] saved config \(profile.name) not upgraded: \(error.localizedDescription)")
                failed = true
            }
        }
        if !failed { await SharedPreferences.savedConfigUpgradeBuild.set(build) }
        return selectedChanged
    }

    /// One saved config and its xray sidecar, read, upgraded and written under
    /// ConfigGenerator.fileLock (Android's SavedConfigUpgrade.upgradeFile): a
    /// subscription refresh cannot write between the read and the write and
    /// then be overwritten. The changes made; none for a missing file.
    static func upgradeFile(configPath: String, name: String) throws -> [String] {
        ConfigGenerator.fileLock.lock()
        defer { ConfigGenerator.fileLock.unlock() }
        guard let text = try? String(contentsOfFile: configPath, encoding: .utf8) else { return [] }
        let found = ConfigGenerator.readSidecars(configPath: configPath)
        let result = ConfigUpgrade.upgrade(text, ConfigUpgrade.Sidecars(
            xray: found.xray, outline: found.outline, wireproxy: found.wireproxy, olcrtc: found.olcrtc))
        if let xray = result.xray {
            try xray.write(toFile: ConfigGenerator.xraySidecarPath(configPath), atomically: true, encoding: .utf8)
        }
        if let json = result.json {
            try json.write(toFile: configPath, atomically: true, encoding: .utf8)
        }
        if !result.changes.isEmpty {
            NSLog("[VPN4TV] saved config \(name) upgraded: \(result.changes.joined(separator: "; "))")
        }
        return result.changes
    }
}
