import Foundation

// VPN4TV: Swift port of com.vpn4tv.app.converter.ConfigGenerator (+ the xray/
// outline/wireproxy sidecar config generators). Turns parsed ProxyConfig values
// into a sing-box config, replacing bridge-transport outbounds with socks→
// loopback outbounds that reach the embedded bridges (started in the NE via
// LibboxStart{Xray,Outline,Wireproxy}...).

/// Loopback SOCKS ports for the embedded bridges. Must match between the
/// socks outbounds in the sing-box config and the bridge sidecar configs.
/// VPN4TV: the canonical range, what is written to disk; the extension moves
/// it to this install's random base when it starts them (BridgePortBase).
enum BridgePorts {
    // VPN4TV: 127.0.0.127 (what Android uses) does not exist on Darwin: XNU only
    // assigns 127.0.0.1 to lo0, so the bridges are told to listen there.
    static let socksHost = "127.0.0.1"
    static let base = 42890                 // xray bucket
    static let outlineOffset = 1000         // outline bucket = base + 1000
    static let wgOffset = 2000              // wireproxy bucket = base + 2000
    static let olcrtcOffset = 3000          // olcrtc bucket = base + 3000
    static let trusttunnelOffset = 4000     // trusttunnel bucket = base + 4000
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

        // xray-managed (xhttp/splithttp): an outbound to the bridge per xray outbound.
        // TCP and UDP: UDP rides inside the TCP connection to the bridge as XUDP
        // (see xrayBridgeOutbound).
        var xrayOutbounds: [[String: Any]] = []
        for i in procs.indices {
            guard let xrayOb = procs[i].xrayOutbound else { continue }
            let port = BridgePorts.base + xrayOutbounds.count
            xrayOutbounds.append(xrayOb)
            procs[i].outbound = xrayBridgeOutbound(tag: procs[i].tag, port: port)
        }

        // outline-managed (ss SIP002). TCP and UDP: UDP rides inside the TCP
        // connection to the bridge (udp_over_tcp), and the bridge sends it to the
        // Outline server as Shadowsocks UDP.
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
            procs[i].outbound = socksLoopback(tag: procs[i].tag, port: port, udpOverTcp: true)
        }

        // AmneziaWG (awg): socks→loopback with ipv4_only so sing-box resolves before
        // CONNECT. TCP and UDP, UDP inside the TCP connection like Outline's; the
        // bridge sends it through the tunnel's netstack.
        var wgInis: [String] = []
        for i in procs.indices {
            guard let ini = procs[i].awgIni else { continue }
            let port = BridgePorts.base + BridgePorts.wgOffset + wgInis.count
            wgInis.append(ini)
            var ob = socksLoopback(tag: procs[i].tag, port: port, udpOverTcp: true)
            ob["domain_strategy"] = "ipv4_only"
            procs[i].outbound = ob
        }

        // olcRTC: the link goes to the bridge whole; ipv4_only so the CONNECT
        // names an IP — the far end dials exactly what it is asked for. TCP only
        // by design.
        var olcrtcUrls: [String] = []
        for i in procs.indices {
            guard let url = procs[i].olcrtcUrl else { continue }
            let port = BridgePorts.base + BridgePorts.olcrtcOffset + olcrtcUrls.count
            olcrtcUrls.append(url)
            var ob = socksLoopback(tag: procs[i].tag, port: port)
            ob["domain_strategy"] = "ipv4_only"
            procs[i].outbound = ob
        }

        // TrustTunnel: the link goes to the client whole (it decodes it). Its SOCKS
        // listener takes names in CONNECT and resolves them through the tunnel. TCP
        // and UDP: UDP by plain SOCKS5 UDP ASSOCIATE (the library does not speak
        // sing-box's UDP over TCP); the relay of our build of the library takes
        // datagrams only from sockets of this process (VPN4TV_IN_PROCESS_BRIDGE).
        // The relay takes addresses only, no names: see resolvesUdpNames.
        var ttUrls: [String] = []
        for i in procs.indices {
            guard let url = procs[i].ttUrl else { continue }
            let port = BridgePorts.base + BridgePorts.trusttunnelOffset + ttUrls.count
            ttUrls.append(url)
            var ob: [String: Any] = ["type": "socks", "tag": procs[i].tag, "server": BridgePorts.socksHost,
                                     "server_port": port, "version": "5"]
            ob["domain_strategy"] = "ipv4_only"
            procs[i].outbound = ob
        }

        // Dedupe tags (sing-box requires unique outbound tags); these three are
        // our own outbounds (buildOutbounds).
        var seen: Set<String> = ["auto", "select", "direct"]
        for i in procs.indices {
            // A link that ends in «#», a vmess «ps» of "": the core gives such a
            // server its number for a tag, and the groups that name it "" ended the start.
            let named = procs[i].outbound.str("tag", procs[i].tag)
            let blank = named.trimmingCharacters(in: .whitespaces).isEmpty
            let orig = !blank ? named : (procs[i].server.isEmpty ? "server" : procs[i].server)
            var tag = orig
            if seen.contains(tag) {
                var n = 2
                while seen.contains("\(orig)_\(n)") { n += 1 }
                tag = "\(orig)_\(n)"
            }
            procs[i].outbound["tag"] = tag
            seen.insert(tag)
        }

        var config: [String: Any] = [
            "log": ["level": LogPrivacy.coreLevel(), "timestamp": true],
            "dns": buildDns(procs),
            "inbounds": [[
                "type": "tun", "tag": "tun-in",
                "address": ["172.19.0.1/30", "fdfe:dcba:9876::1/126"],
                // VPN4TV: no "stack": sing-tun picks mixed by itself, and gvisor
                // under includeAllNetworks, which refuses a pinned mixed.
                "auto_route": true, "strict_route": true,
            ]],
            "outbounds": buildOutbounds(procs),
            "route": buildRoute(procs),
        ]
        // VPN4TV: the cache file always: the core keeps the server picked in
        // "select" there (selector LoadSelected/StoreSelected), so the pick
        // survives a reconnect and every reload. The fake addresses go in only
        // with FakeDNS.
        var cacheFile: [String: Any] = ["enabled": true]
        if fakeDnsEnabled(procs) {
            cacheFile["store_fakeip"] = true
        }
        config["experimental"] = ["cache_file": cacheFile]

        let xrayJSON = xrayOutbounds.isEmpty ? nil : XrayConfigGenerator.build(xrayOutbounds).0
        let outlineJSON = outlineUrls.isEmpty ? nil : OutlineConfigGenerator.build(outlineUrls, firstPort: BridgePorts.base + BridgePorts.outlineOffset)
        let wgJSON = wgInis.isEmpty ? nil : WgConfigGenerator.build(wgInis, firstPort: BridgePorts.base + BridgePorts.wgOffset)
        let olcrtcJSON = olcrtcUrls.isEmpty ? nil : OlcrtcConfigGenerator.build(olcrtcUrls, firstPort: BridgePorts.base + BridgePorts.olcrtcOffset)
        let ttJSON = ttUrls.isEmpty ? nil : TtConfigGenerator.build(ttUrls, firstPort: BridgePorts.base + BridgePorts.trusttunnelOffset)

        return GeneratedConfig(singbox: JSON.string(config), xrayJSON: xrayJSON, outlineJSON: outlineJSON, wireproxyJSON: wgJSON, olcrtcJSON: olcrtcJSON, ttJSON: ttJSON)
    }

    /// A socks outbound to a bridge on the loopback. With udpOverTcp, sing-box's UDP
    /// over TCP: the datagrams travel framed inside the same authenticated TCP
    /// connection (the core's bridges serve it since bridge-udp), so nothing
    /// listens for UDP on the loopback and the bridge password covers UDP as well.
    /// Without it the outbound carries TCP only.
    private static func socksLoopback(tag: String, port: Int, udpOverTcp: Bool = false) -> [String: Any] {
        var ob: [String: Any] = ["type": "socks", "tag": tag, "server": BridgePorts.socksHost, "server_port": port, "version": "5"]
        if udpOverTcp {
            ob["udp_over_tcp"] = ["enabled": true, "version": 2]
        } else {
            ob["network"] = "tcp"
        }
        return ob
    }

    /// sing-box's outbound to the xray bridge inbound on port: VLESS without TLS
    /// over the loopback, with the UUID placeholder BridgeAuth replaces at start.
    /// UDP goes as XUDP inside the same TCP connection, which xray takes on
    /// through the outbound it was given; no network limit. As Native 5.4.0
    /// (ConfigGenerator.toXrayBridgeOutbound), without bind_interface (see BridgePorts).
    static func xrayBridgeOutbound(tag: String, port: Int) -> [String: Any] {
        ["type": "vless", "tag": tag, "server": BridgePorts.socksHost, "server_port": port,
         "uuid": BridgeAuth.uuidPlaceholder, "packet_encoding": "xudp"]
    }

    /// Its outbound goes to one of our local bridges (xray included). DNS through
    /// those goes over TCP, see dnsOverTcp.
    private static func reachesBridge(_ p: ProxyConfig) -> Bool {
        p.xrayOutbound != nil || p.outlineUrl != nil || p.outlineDynamicUrl != nil || p.awgIni != nil || p.olcrtcUrl != nil || p.ttUrl != nil
    }

    /// Routed through a local bridge other than xray: what FakeDNS and the IPv4-only
    /// strategy look at. An Outline dynamic key is an Outline bridge like a plain one.
    private static func isBridged(_ p: ProxyConfig) -> Bool {
        p.outlineUrl != nil || p.outlineDynamicUrl != nil || p.awgIni != nil || p.olcrtcUrl != nil || p.ttUrl != nil
    }

    /// A UDP flow to a FakeDNS address reaches the outbound with the name, and
    /// sing-box's socks client writes that name into every datagram; the TrustTunnel
    /// relay drops such datagrams (it takes addresses only). So a profile with
    /// FakeDNS and a TrustTunnel outbound resolves the names of its UDP flows on the
    /// route, through dns-remote (the tunnel), right after hijack-dns. A profile made
    /// only of bridges has no FakeDNS. As Android's resolvesUdpNames.
    private static func resolvesUdpNames(_ proxies: [ProxyConfig]) -> Bool {
        fakeDnsEnabled(proxies) && proxies.contains { $0.ttUrl != nil }
    }

    static let udpResolveRule: [String: Any] = ["network": "udp", "action": "resolve", "server": "dns-remote", "strategy": "prefer_ipv4"]

    /// An outbound to one of our local bridges as the generator writes it: a socks
    /// outbound to the bridge host, or the vless outbound to the xray bridge.
    static func isBridgeOutbound(_ outbound: [String: Any]) -> Bool {
        let type = outbound.str("type")
        return outbound.str("server") == BridgePorts.socksHost && (type == "socks" || type == "vless")
    }

    /// True when root (a generated config) can send DNS through one of our bridges,
    /// or through a proxy that carries no UDP at all (carriesNoUdp). Remote DNS then
    /// goes over TCP: olcRTC and naive carry nothing else (the core refuses UDP for a
    /// chosen naive server, 2026-11-25), and over Outline, AmneziaWG and xray the
    /// bridge's TCP path is the one known to work. ConfigUpgrade checks it on saved
    /// configs (ConfigTransforms no longer puts a UDP server into dns-remote). As
    /// Android's dnsOverTcp.
    static func dnsOverTcp(_ root: [String: Any]) -> Bool {
        (root["outbounds"] as? [[String: Any]] ?? []).contains { isBridgeOutbound($0) || carriesNoUdp($0) }
    }

    /// outbound is a proxy sing-box cannot send UDP through (carriesUdp): naive
    /// without UDP over TCP (our naive servers are Caddy's forwardproxy, which does
    /// not speak it), http, the socks outbound to olcRTC. Groups, direct and the
    /// like are not proxies. As Android's carriesNoUdp.
    static func carriesNoUdp(_ outbound: [String: Any]) -> Bool {
        !["selector", "urltest", "direct", "block", "dns"].contains(outbound.str("type")) && !carriesUdp(outbound)
    }

    /// The TCP form of a DNS server type, for DNS that must not go over UDP: plain
    /// DNS over TCP for udp, DNS over TLS for DNS over QUIC, DoH over HTTP/2 for DoH
    /// over HTTP/3. TCP types stay as they are.
    static func tcpDnsType(_ type: String) -> String {
        switch type {
        case "udp": return "tcp"
        case "quic": return "tls"
        case "h3": return "https"
        default: return type
        }
    }

    /// Whether sing-box can send UDP through outbound, one of a generated config's
    /// proxies. The socks outbound to olcRTC carries TCP only (network = tcp), as did
    /// the socks outbounds to xray before; the vless outbound to the xray bridge
    /// carries XUDP; Outline and AmneziaWG carry UDP over TCP; naive carries UDP only
    /// over TCP, when that is on; http never.
    static func carriesUdp(_ outbound: [String: Any]) -> Bool {
        switch outbound.str("type") {
        case "selector", "urltest", "direct", "block", "dns", "http": return false
        case "naive":
            if outbound["udp_over_tcp"] as? Bool == true { return true }
            return (outbound["udp_over_tcp"] as? [String: Any])?["enabled"] as? Bool == true
        default: return outbound.str("network") != "tcp"
        }
    }

    // MARK: - DNS

    /// FakeDNS for profiles with at least one native sing-box / xray outbound; off
    /// for profiles made only of bridges, as before.
    private static func fakeDnsEnabled(_ proxies: [ProxyConfig]) -> Bool {
        !proxies.allSatisfy(isBridged)
    }

    private static func buildDns(_ proxies: [ProxyConfig]) -> [String: Any] {
        // DNS goes through the tunnel ("select") for every profile. Profiles made
        // only of bridges used to resolve without a detour, i.e. around the tunnel
        // with the real address, because no bridge carried UDP. Where a bridge can
        // be picked, the remote server is asked over TCP (see dnsOverTcp).
        let allBridged = proxies.allSatisfy(isBridged)
        let overTcp = proxies.contains { reachesBridge($0) || carriesNoUdp($0.outbound) }
        let dns = ProxyParser.lastDns

        func parseDnsUrl(_ url: String) -> (String, String) {
            if url.hasPrefix("https://") { return ("https", String(url.dropFirst("https://".count)).components(separatedBy: "/").first ?? "") }
            if url.hasPrefix("tls://") { return ("tls", String(url.dropFirst("tls://".count)).components(separatedBy: "/").first ?? "") }
            if url.hasPrefix("quic://") { return ("quic", String(url.dropFirst("quic://".count)).components(separatedBy: "/").first ?? "") }
            if url.hasPrefix("h3://") { return ("h3", String(url.dropFirst("h3://".count)).components(separatedBy: "/").first ?? "") }
            return ("udp", url.replacingOccurrences(of: "udp://", with: ""))
        }
        let (parsedRemoteType, remoteServer) = parseDnsUrl(dns.remoteDns)
        let remoteType = overTcp ? tcpDnsType(parsedRemoteType) : parsedRemoteType
        let (directType, directServer) = parseDnsUrl(dns.directDns)
        let fakeDns = fakeDnsEnabled(proxies)

        var servers: [[String: Any]] = [
            ["type": remoteType, "tag": "dns-remote", "server": remoteServer, "domain_resolver": "dns-direct", "detour": "select"],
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
        if allBridged { result["strategy"] = "ipv4_only" }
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
        // UDP never goes "direct" behind the user's back any more: that sent QUIC,
        // calls, WebRTC and the like around the tunnel with the real address.
        // Outline, AmneziaWG and xray carry UDP now. A profile where no proxy
        // carries UDP (only olcRTC, naive without UDP over TCP) refuses UDP
        // outright, last: apps take it as "no QUIC" and fall back to TCP at once.
        // The device's clock sync (NTP) goes direct just ahead of the refusal: a
        // clock that is off fails every TLS handshake. The bypass-LAN rule and
        // Russia direct go ahead of the refusal too (RussiaDirect.keepUdpRejectLast).
        // The outbounds are final here: the bridge loops above rewrote them.
        let noUdp = !proxies.contains { carriesUdp($0.outbound) }
        var rules: [[String: Any]] = [
            ["action": "sniff"],
            ["protocol": "dns", "action": "hijack-dns"],
        ]
        // Addresses, not names, in UDP to TrustTunnel; never in the same profile as
        // the refusal below (a TrustTunnel outbound carries UDP).
        if resolvesUdpNames(proxies) { rules.append(udpResolveRule) }
        if noUdp {
            rules.append(["network": "udp", "port": 123, "action": "route", "outbound": "direct"])
            rules.append(["network": "udp", "action": "reject"])
        }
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
    static func ttSidecarPath(_ configPath: String) -> String { configPath + ".tt.json" }

    /// VPN4TV: serializes the writes of a profile's config and sidecars
    /// (writeAll) with SavedConfigUpgrade, which rewrites saved configs once
    /// after an update, as Android's ConfigGenerator.fileLock: a refresh at
    /// launch must not be overwritten by an upgrade of the file it replaced.
    /// Both run in the app's process. Not reentrant.
    public static let fileLock = NSLock()

    /// Write the sing-box config to configPath and each sidecar next to it,
    /// deleting stale sidecars the new result no longer needs. Mirrors Android
    /// ConfigGenerator.writeAll. Call after generateFull when saving a profile.
    public static func writeAll(configPath: String, _ result: GeneratedConfig) throws {
        fileLock.lock()
        defer { fileLock.unlock() }
        try result.singbox.write(toFile: configPath, atomically: true, encoding: .utf8)
        try writeOrDelete(xraySidecarPath(configPath), result.xrayJSON)
        try writeOrDelete(outlineSidecarPath(configPath), result.outlineJSON)
        try writeOrDelete(wireproxySidecarPath(configPath), result.wireproxyJSON)
        try writeOrDelete(olcrtcSidecarPath(configPath), result.olcrtcJSON)
        try writeOrDelete(ttSidecarPath(configPath), result.ttJSON)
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
    public static func readSidecars(configPath: String) -> (xray: String?, outline: String?, wireproxy: String?, olcrtc: String?, tt: String?) {
        func read(_ p: String) -> String? {
            guard FileManager.default.fileExists(atPath: p) else { return nil }
            return try? String(contentsOfFile: p, encoding: .utf8)
        }
        return (read(xraySidecarPath(configPath)), read(outlineSidecarPath(configPath)), read(wireproxySidecarPath(configPath)), read(olcrtcSidecarPath(configPath)), read(ttSidecarPath(configPath)))
    }
}

// MARK: - Sidecar config generators

/// One VLESS inbound per xray-managed outbound, not SOCKS5: sing-box's vless
/// outbound sends UDP as XUDP inside the same TCP connection, so UDP gets through
/// the bridge without a UDP port on the loopback, and the client id covers it as it
/// covers TCP (SOCKS5 UDP carries no credentials). The id written here is
/// BridgeAuth.uuidPlaceholder; BridgeAuth puts the per-process one in at start.
enum XrayConfigGenerator {
    /// Returns (json, portMap) where portMap[i] is the inbound port for xrayOutbounds[i].
    static func build(_ xrayOutbounds: [[String: Any]]) -> (String, [Int]) {
        let portMap = xrayOutbounds.indices.map { BridgePorts.base + $0 }
        var inbounds: [[String: Any]] = []
        var outbounds: [[String: Any]] = []
        var rules: [[String: Any]] = []
        for (i, xrayOb) in xrayOutbounds.enumerated() {
            let inboundTag = "vless-in-\(i)", outboundTag = "proxy-\(i)"
            inbounds.append([
                "tag": inboundTag, "listen": BridgePorts.socksHost, "port": portMap[i], "protocol": "vless",
                "settings": ["clients": [["id": BridgeAuth.uuidPlaceholder]], "decryption": "none"],
                "sniffing": ["enabled": true, "destOverride": ["http", "tls"]],
            ])
            var ob = xrayOb
            ob["tag"] = outboundTag
            outbounds.append(ob)
            rules.append(["type": "field", "inboundTag": [inboundTag], "outboundTag": outboundTag])
        }
        outbounds.append(["tag": "direct", "protocol": "freedom"])
        let config: [String: Any] = [
            "log": LogPrivacy.xrayLog(),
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

/// The sidecar the TrustTunnel bridge starts from: {"endpoints": [{"url", "port",
/// "listen"}]}, one client per link, in the bucket after olcRTC's.
enum TtConfigGenerator {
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
