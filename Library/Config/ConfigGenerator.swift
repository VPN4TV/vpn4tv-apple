import Foundation

// VPN4TV: Swift port of com.vpn4tv.app.converter.ConfigGenerator (+ the xray/
// outline/wireproxy sidecar config generators). Turns parsed ProxyConfig values
// into a sing-box config, replacing bridge-transport outbounds with socks→
// loopback outbounds that reach the embedded bridges (started in the NE via
// LibboxStart{Xray,Outline,Wireproxy}...).

/// Loopback SOCKS ports for the embedded bridges. Must match between the
/// socks outbounds in the sing-box config and the bridge sidecar configs.
enum BridgePorts {
    // VPN4TV: 127.0.0.127 (what Android uses) does not exist on Darwin: XNU only
    // assigns 127.0.0.1 to lo0, so the bridges are told to listen there.
    static let socksHost = "127.0.0.1"
    static let base = 42890                 // xray bucket
    static let outlineOffset = 1000         // outline bucket = base + 1000
    static let wgOffset = 2000              // wireproxy bucket = base + 2000
    static let olcrtcOffset = 3000          // olcrtc bucket = base + 3000
}

public enum ConfigGenerator {
    /// The FakeDNS ranges; injectBypassLanRule carves them out of the LAN bypass.
    static let fakeIPInet4Range = "198.18.0.0/15"
    static let fakeIPInet6Range = "fc00::/18"

    public static func generateFull(_ input: [ProxyConfig]) throws -> GeneratedConfig {
        guard !input.isEmpty else { throw ConfigError.noProxies }
        var procs = input

        // Native sing-box passthrough
        if procs.count == 1 && procs[0].type == "singbox" {
            return GeneratedConfig(singbox: JSON.string(procs[0].outbound), xrayJSON: nil, outlineJSON: nil, wireproxyJSON: nil)
        }

        // xray-managed (xhttp/splithttp): socks→loopback outbound per xray outbound
        var xrayOutbounds: [[String: Any]] = []
        for i in procs.indices {
            guard let xrayOb = procs[i].xrayOutbound else { continue }
            let port = BridgePorts.base + xrayOutbounds.count
            xrayOutbounds.append(xrayOb)
            procs[i].outbound = socksLoopback(tag: procs[i].tag, port: port)
        }

        // outline-managed (ss SIP002)
        var outlineUrls: [String] = []
        for i in procs.indices {
            // A dynamic key has no server yet; it is marked and fetched later.
            let entry: String
            if let dynamic = procs[i].outlineDynamicUrl {
                entry = OutlineConfigGenerator.dynamicPrefix + dynamic
            } else if let url = procs[i].outlineUrl {
                entry = url
            } else {
                continue
            }
            let port = BridgePorts.base + BridgePorts.outlineOffset + outlineUrls.count
            outlineUrls.append(entry)
            procs[i].outbound = socksLoopback(tag: procs[i].tag, port: port)
        }

        // AmneziaWG (awg): socks→loopback with ipv4_only so sing-box resolves before CONNECT
        var wgInis: [String] = []
        for i in procs.indices {
            guard let ini = procs[i].awgIni else { continue }
            let port = BridgePorts.base + BridgePorts.wgOffset + wgInis.count
            wgInis.append(ini)
            var ob = socksLoopback(tag: procs[i].tag, port: port)
            ob["domain_strategy"] = "ipv4_only"
            procs[i].outbound = ob
        }

        // olcRTC: the link goes to the bridge whole; ipv4_only so the CONNECT
        // names an IP — the far end dials exactly what it is asked for.
        var olcrtcUrls: [String] = []
        for i in procs.indices {
            guard let url = procs[i].olcrtcUrl else { continue }
            let port = BridgePorts.base + BridgePorts.olcrtcOffset + olcrtcUrls.count
            olcrtcUrls.append(url)
            var ob = socksLoopback(tag: procs[i].tag, port: port)
            ob["domain_strategy"] = "ipv4_only"
            procs[i].outbound = ob
        }

        // Dedupe tags (sing-box requires unique outbound tags)
        var seen = Set<String>()
        for i in procs.indices {
            let orig = procs[i].outbound.str("tag", procs[i].tag)
            var tag = orig
            if seen.contains(tag) {
                var n = 2
                while seen.contains("\(orig)_\(n)") { n += 1 }
                tag = "\(orig)_\(n)"
                procs[i].outbound["tag"] = tag
            }
            seen.insert(tag)
        }

        var config: [String: Any] = [
            "log": ["level": "info", "timestamp": true],
            "dns": buildDns(procs),
            "inbounds": [[
                "type": "tun", "tag": "tun-in",
                "address": ["172.19.0.1/30", "fdfe:dcba:9876::1/126"],
                "auto_route": true, "strict_route": true, "stack": "mixed",
            ]],
            "outbounds": buildOutbounds(procs),
            "route": buildRoute(procs),
        ]
        if fakeDnsEnabled(procs) {
            config["experimental"] = ["cache_file": ["enabled": true, "store_fakeip": true]]
        }

        let xrayJSON = xrayOutbounds.isEmpty ? nil : XrayConfigGenerator.build(xrayOutbounds).0
        let outlineJSON = outlineUrls.isEmpty ? nil : OutlineConfigGenerator.build(outlineUrls, firstPort: BridgePorts.base + BridgePorts.outlineOffset)
        let wgJSON = wgInis.isEmpty ? nil : WgConfigGenerator.build(wgInis, firstPort: BridgePorts.base + BridgePorts.wgOffset)
        let olcrtcJSON = olcrtcUrls.isEmpty ? nil : OlcrtcConfigGenerator.build(olcrtcUrls, firstPort: BridgePorts.base + BridgePorts.olcrtcOffset)

        return GeneratedConfig(singbox: JSON.string(config), xrayJSON: xrayJSON, outlineJSON: outlineJSON, wireproxyJSON: wgJSON, olcrtcJSON: olcrtcJSON)
    }

    private static func socksLoopback(tag: String, port: Int) -> [String: Any] {
        ["type": "socks", "tag": tag, "server": BridgePorts.socksHost, "server_port": port,
         "version": "5", "network": "tcp"]
    }

    // MARK: - DNS

    private static func fakeDnsEnabled(_ proxies: [ProxyConfig]) -> Bool {
        !proxies.allSatisfy { $0.outlineUrl != nil || $0.awgIni != nil || $0.olcrtcUrl != nil }
    }

    private static func buildDns(_ proxies: [ProxyConfig]) -> [String: Any] {
        let allTcpBridged = proxies.allSatisfy { $0.outlineUrl != nil || $0.awgIni != nil || $0.olcrtcUrl != nil }
        let proxyTag: String? = allTcpBridged ? nil : "select"
        let dns = ProxyParser.lastDns

        func parseDnsUrl(_ url: String) -> (String, String) {
            if url.hasPrefix("https://") { return ("https", String(url.dropFirst("https://".count)).components(separatedBy: "/").first ?? "") }
            if url.hasPrefix("tls://") { return ("tls", String(url.dropFirst("tls://".count)).components(separatedBy: "/").first ?? "") }
            if url.hasPrefix("quic://") { return ("quic", String(url.dropFirst("quic://".count)).components(separatedBy: "/").first ?? "") }
            if url.hasPrefix("h3://") { return ("h3", String(url.dropFirst("h3://".count)).components(separatedBy: "/").first ?? "") }
            return ("udp", url.replacingOccurrences(of: "udp://", with: ""))
        }
        let (remoteType, remoteServer) = parseDnsUrl(dns.remoteDns)
        let (directType, directServer) = parseDnsUrl(dns.directDns)
        let fakeDns = fakeDnsEnabled(proxies)

        var remote: [String: Any] = ["type": remoteType, "tag": "dns-remote", "server": remoteServer, "domain_resolver": "dns-direct"]
        if let proxyTag { remote["detour"] = proxyTag }
        var servers: [[String: Any]] = [
            remote,
            ["type": directType, "tag": "dns-direct", "server": directServer],
        ]
        if fakeDns {
            servers.append(["type": "fakeip", "tag": "dns-fakeip", "inet4_range": fakeIPInet4Range, "inet6_range": fakeIPInet6Range])
        }
        // sing-box 1.12+: the `{outbound: "any", server: "dns-direct"}` rule is
        // deprecated; dial-field/domain resolution now uses
        // route.default_domain_resolver (set in buildRoute). Keep only the
        // fakeip/reject query-type rules here.
        var rules: [[String: Any]] = []
        if fakeDns {
            rules.append(["query_type": ["HTTPS", "SVCB"], "action": "reject"])
            rules.append(["query_type": ["A", "AAAA"], "server": "dns-fakeip"])
        }
        var result: [String: Any] = ["servers": servers, "rules": rules]
        if allTcpBridged { result["strategy"] = "ipv4_only" }
        return result
    }

    // MARK: - Outbounds

    private static func buildOutbounds(_ proxies: [ProxyConfig]) -> [[String: Any]] {
        var outbounds: [[String: Any]] = []
        outbounds.append([
            "type": "urltest", "tag": "auto",
            "outbounds": proxies.map { $0.outbound.str("tag", $0.tag) },
            "url": "https://cp.cloudflare.com/", "interval": "5m", "tolerance": 50,
        ])
        outbounds.append([
            "type": "selector", "tag": "select",
            "outbounds": ["auto"] + proxies.map { $0.outbound.str("tag", $0.tag) },
            "default": "auto",
        ])
        for proxy in proxies { outbounds.append(proxy.outbound) }
        outbounds.append(["type": "direct", "tag": "direct"])
        return outbounds
    }

    private static func buildRoute(_ proxies: [ProxyConfig]) -> [String: Any] {
        let allTcpBridged = proxies.allSatisfy { $0.outlineUrl != nil || $0.awgIni != nil || $0.olcrtcUrl != nil }
        var rules: [[String: Any]] = [
            ["action": "sniff"],
            ["protocol": "dns", "action": "hijack-dns"],
        ]
        if allTcpBridged { rules.append(["network": "udp", "outbound": "direct"]) }
        // sing-box 1.12+: resolve outbound-server domains + dial fields via
        // dns-direct (replaces the deprecated `{outbound:"any"}` DNS rule and
        // silences the "missing route.default_domain_resolver" warning).
        return [
            "rules": rules,
            "auto_detect_interface": true,
            "final": "select",
            "default_domain_resolver": ["server": "dns-direct"],
        ]
    }

    enum ConfigError: Error { case noProxies }

    // MARK: - Sidecar files (bridge configs stored next to the sing-box config)

    static func xraySidecarPath(_ configPath: String) -> String { configPath + ".xray.json" }
    static func outlineSidecarPath(_ configPath: String) -> String { configPath + ".outline.json" }
    static func wireproxySidecarPath(_ configPath: String) -> String { configPath + ".wg.json" }
    static func olcrtcSidecarPath(_ configPath: String) -> String { configPath + ".olcrtc.json" }

    /// Write the sing-box config to configPath and each sidecar next to it,
    /// deleting stale sidecars the new result no longer needs. Mirrors Android
    /// ConfigGenerator.writeAll. Call after generateFull when saving a profile.
    public static func writeAll(configPath: String, _ result: GeneratedConfig) throws {
        try result.singbox.write(toFile: configPath, atomically: true, encoding: .utf8)
        try writeOrDelete(xraySidecarPath(configPath), result.xrayJSON)
        try writeOrDelete(outlineSidecarPath(configPath), result.outlineJSON)
        try writeOrDelete(wireproxySidecarPath(configPath), result.wireproxyJSON)
        try writeOrDelete(olcrtcSidecarPath(configPath), result.olcrtcJSON)
    }

    private static func writeOrDelete(_ path: String, _ content: String?) throws {
        if let content {
            try content.write(toFile: path, atomically: true, encoding: .utf8)
        } else if FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    /// Read the sidecar bridge configs sitting next to configPath (nil if absent).
    /// The app passes these into the NE start options; the NE starts the bridges.
    public static func readSidecars(configPath: String) -> (xray: String?, outline: String?, wireproxy: String?, olcrtc: String?) {
        func read(_ p: String) -> String? {
            guard FileManager.default.fileExists(atPath: p) else { return nil }
            return try? String(contentsOfFile: p, encoding: .utf8)
        }
        return (read(xraySidecarPath(configPath)), read(outlineSidecarPath(configPath)), read(wireproxySidecarPath(configPath)), read(olcrtcSidecarPath(configPath)))
    }
}

// MARK: - Sidecar config generators

enum XrayConfigGenerator {
    /// Returns (json, portMap) where portMap[i] is the SOCKS5 port for xrayOutbounds[i].
    static func build(_ xrayOutbounds: [[String: Any]]) -> (String, [Int]) {
        let portMap = xrayOutbounds.indices.map { BridgePorts.base + $0 }
        var inbounds: [[String: Any]] = []
        var outbounds: [[String: Any]] = []
        var rules: [[String: Any]] = []
        for (i, xrayOb) in xrayOutbounds.enumerated() {
            let inboundTag = "socks-in-\(i)", outboundTag = "proxy-\(i)"
            inbounds.append([
                "tag": inboundTag, "listen": BridgePorts.socksHost, "port": portMap[i], "protocol": "socks",
                "settings": ["auth": "noauth", "udp": true],
                "sniffing": ["enabled": true, "destOverride": ["http", "tls"]],
            ])
            var ob = xrayOb
            ob["tag"] = outboundTag
            outbounds.append(ob)
            rules.append(["type": "field", "inboundTag": [inboundTag], "outboundTag": outboundTag])
        }
        outbounds.append(["tag": "direct", "protocol": "freedom"])
        let config: [String: Any] = [
            "log": ["loglevel": "debug"],
            "inbounds": inbounds, "outbounds": outbounds,
            "routing": ["domainStrategy": "AsIs", "rules": rules],
        ]
        return (JSON.string(config), portMap)
    }
}

enum OutlineConfigGenerator {
    /// Marks an entry that still has to be fetched from a dynamic key.
    static let dynamicPrefix = "dynamic:"

    static func build(_ outlineUrls: [String], firstPort: Int) -> String {
        let endpoints = outlineUrls.enumerated().map { index, value -> [String: Any] in
            if value.hasPrefix(dynamicPrefix) {
                return ["dynamicUrl": String(value.dropFirst(dynamicPrefix.count)), "port": firstPort + index, "listen": BridgePorts.socksHost]
            }
            return ["url": value, "port": firstPort + index, "listen": BridgePorts.socksHost]
        }
        return JSON.string(["endpoints": endpoints])
    }
}

enum OlcrtcConfigGenerator {
    static func build(_ urls: [String], firstPort: Int) -> String {
        let endpoints = urls.enumerated().map { ["url": $1, "port": firstPort + $0, "listen": BridgePorts.socksHost] as [String: Any] }
        return JSON.string(["endpoints": endpoints])
    }
}

enum WgConfigGenerator {
    static func build(_ inis: [String], firstPort: Int) -> String {
        let endpoints = inis.enumerated().map { ["ini": $1, "port": firstPort + $0, "listen": BridgePorts.socksHost] as [String: Any] }
        return JSON.string(["endpoints": endpoints])
    }
}
