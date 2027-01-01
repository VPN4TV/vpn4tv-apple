import Foundation

// VPN4TV: Swift port of com.vpn4tv.app.converter.ProxyParser.
// Parses proxy URIs / Xray JSON / sing-box JSON / base64 subscriptions into
// ProxyConfig values that ConfigGenerator turns into a sing-box config.
// Bridge transports (xhttp/splithttp, Outline-SIP002, AmneziaWG) are detected
// and carried in the sidecar fields; the bridge runtimes live in our libbox
// (LibboxStartXrayInstance/StartOutlineBridge/StartWireproxyBridge).
public enum ProxyParser {

    // Direct DNS from the single-source registry (Quad9-first).
    static let directDnsFallback = DnsProviders.udpCandidates.first ?? "9.9.9.9"
    static let directDnsFallback2 = DnsProviders.udpCandidates.dropFirst().first ?? "149.112.112.112"

    /// Last DNS extracted from an Xray JSON subscription (read by ConfigGenerator).
    static var lastDns = SubscriptionDns(remoteDns: "https://8.8.8.8/dns-query", directDns: directDnsFallback)

    // Transports sing-box handles natively; anything else on vless/xray goes via the xray bridge.
    private static let singboxTransports: Set<String> = ["tcp", "raw", "ws", "grpc", "http", "h2", "httpupgrade", "quic"]

    /// A transport's name as the rest of the parser knows it: lower case, «tcp»
    /// for none, «ws» for «websocket».
    private static func transportName(_ name: String?) -> String {
        let low = ProxyURI.bare(name ?? "").lowercased()
        return low.isEmpty ? "tcp" : low == "websocket" ? "ws" : low
    }

    /// «h2,http/1.1» taken apart, nil for none: an empty name in the list fails
    /// the whole TLS handshake.
    private static func alpnList(_ list: String?) -> [String]? {
        let names = (list ?? "").split(separator: ",").map(String.init)
        return names.isEmpty ? nil : names
    }

    // MARK: - dispatch

    static func parse(_ line: String) -> ProxyConfig? {
        guard let proxy = parseAny(line).map(ServerNames.plain), knownFingerprint(proxy), usableReality(proxy) else { return nil }
        return proxy
    }

    private static func parseAny(_ line: String) -> ProxyConfig? {
        let written = ProxyURI.bare(line)
        if written.isEmpty || written.hasPrefix("#") || written.hasPrefix("//") { return nil }
        // A scheme has no case: «Vless://» is what a phone's keyboard makes of it.
        let t = written.range(of: "://").map { written[..<$0.lowerBound].lowercased() + written[$0.lowerBound...] } ?? written
        if t.hasPrefix("vless://") { return parseVless(t) }
        if t.hasPrefix("vmess://") { return parseVmess(t) }
        if t.hasPrefix("hysteria2://") || t.hasPrefix("hy2://") { return parseHysteria2(t) }
        if t.hasPrefix("trojan://") { return parseTrojan(t) }
        if t.hasPrefix("ss://") { return parseShadowsocks(t) }
        if t.hasPrefix("ssconf://") { return parseOutlineDynamicKey(t) }
        if t.hasPrefix("naive+https://") || t.hasPrefix("naive+quic://") { return parseNaive(t) }
        if t.hasPrefix("wg://") { return parseWgUri(t) }
        if AmneziaLinks.isAwgLink(t) { return AmneziaLinks.awgConfig(t).flatMap(parseWgIni) }
        if AmneziaLinks.isVPNLink(t) { return parseAmneziaVpn(t).first }
        if t.hasPrefix("tt://") { return parseTrustTunnel(t) }
        // olcRTC is out of the core (2026-11-02, as in Native 5.4.2): such a key is
        // left out, the rest of the profile works.
        if t.hasPrefix("olcrtc://") {
            NSLog("[VPN4TV] skipping an olcrtc:// key: olcRTC is not supported")
            return nil
        }
        return nil
    }

    /// tt://?<base64url TLV>[#<label>] — the '?' is optional. The link is decoded by
    /// the TrustTunnel library on the device; here it is only kept, with a tag. The
    /// subscription server may write a label after '#'; only the part before it is
    /// the key. Without a usable label a short fingerprint keeps several TrustTunnel
    /// keys apart. Port of ProxyParser.kt parseTrustTunnel (Android 5.4.3).
    private static func parseTrustTunnel(_ uri: String) -> ProxyConfig? {
        var body = String(uri.dropFirst("tt://".count))
        if body.hasPrefix("?") { body.removeFirst() }
        let payload: String
        var label = ""
        if let hash = body.firstIndex(of: "#") {
            payload = String(body[..<hash])
            let fragment = String(body[body.index(after: hash)...]).replacingOccurrences(of: "+", with: "%2B")
            label = (fragment.removingPercentEncoding ?? "").trimmingCharacters(in: .whitespaces)
        } else {
            payload = body
        }
        guard !payload.isEmpty, payload.range(of: "^[A-Za-z0-9_=-]+$", options: .regularExpression) != nil else { return nil }
        return ProxyConfig(tag: label.isEmpty ? "TrustTunnel \(payload.suffix(6))" : label, type: "trusttunnel",
                           server: "", serverPort: 0, outbound: [:], ttUrl: "tt://?\(payload)")
    }

    /// olcrtc://<provider>?<transport>[<params>]@<room>#<key>$<comment>
    ///
    /// Only the comment is needed here, for the tag; the link goes to the bridge
    /// whole. The room is a URL for Jitsi, so this is not a real URI and the
    /// generic parser must stay away from it.
    private static func parseOlcrtc(_ uri: String) -> ProxyConfig? {
        let body = String(uri.dropFirst("olcrtc://".count))
        var comment = ""
        var withoutComment = body
        if let dollar = body.lastIndex(of: "$") {
            comment = (String(body[body.index(after: dollar)...]).removingPercentEncoding ?? "").trimmingCharacters(in: .whitespaces)
            withoutComment = String(body[..<dollar])
        }
        guard let question = withoutComment.firstIndex(of: "?"), question > withoutComment.startIndex,
              let at = withoutComment.firstIndex(of: "@"), at > question,
              let hash = withoutComment.lastIndex(of: "#"), hash > at
        else { return nil }
        let provider = withoutComment[..<question].lowercased()
        let room = String(withoutComment[withoutComment.index(after: at)..<hash])
        let key = String(withoutComment[withoutComment.index(after: hash)...])
        guard !room.isEmpty, key.count == 64, key.allSatisfy({ $0.isHexDigit }) else { return nil }
        let server = URL(string: room)?.host ?? room
        return ProxyConfig(tag: comment.isEmpty ? "olcRTC \(provider)" : comment, type: "olcrtc",
                           server: server, serverPort: 0, outbound: [:], olcrtcUrl: uri)
    }

    /// The uTLS fingerprint names the core knows, lower case: the core's own
    /// (common/tls/utls_client.go, uTLSClientHelloID) and Xray's pinned names
    /// (xrayFingerprints there). A key whose fp is none of them would fail the
    /// start of the whole profile with "unknown uTLS fingerprint", so it is left
    /// out with a warning; another fingerprint is never put in its place.
    /// The same list as KNOWN_FINGERPRINTS in Native's ProxyParser.kt.
    static let knownFingerprints: Set<String> = [
        "", "chrome", "chrome_psk", "chrome_psk_shuffle", "chrome_padding_psk_shuffle", "chrome_pq", "chrome_pq_psk",
        "chrome133", "hellochrome_133", "firefox", "hellofirefox_148", "edge", "safari", "hellosafari_26_3",
        "360", "qq", "ios", "android", "random", "randomized",
        "hellofirefox_99", "hellofirefox_102", "hellofirefox_105", "hellofirefox_120",
        "hellochrome_83", "hellochrome_87", "hellochrome_96", "hellochrome_100", "hellochrome_102",
        "hellochrome_106_shuffle", "hellochrome_120", "hellochrome_131", "helloios_13", "helloios_14",
        "helloedge_85", "helloedge_106", "hellosafari_16_0", "hello360_11_0", "helloqq_11_1",
        "hellogolang", "hellorandomized", "hellorandomizedalpn", "hellorandomizednoalpn",
        "hellofirefox_auto", "hellofirefox_55", "hellofirefox_56", "hellofirefox_63", "hellofirefox_65",
        "hellochrome_auto", "hellochrome_58", "hellochrome_62", "hellochrome_70", "hellochrome_72",
        "helloios_auto", "helloios_11_1", "helloios_12_1", "helloandroid_11_okhttp", "helloedge_auto",
        "hellosafari_auto", "hello360_auto", "hello360_7_5", "helloqq_auto",
        "hellochrome_100_psk", "hellochrome_112_psk_shuf", "hellochrome_114_padding_psk_shuf",
        "hellochrome_115_pq", "hellochrome_115_pq_psk", "hellochrome_120_pq",
    ]

    /// False for a proxy whose uTLS fingerprint the core does not know (see knownFingerprints).
    /// The flow for the core's VLESS, which takes "" and "xtls-rprx-vision" only. "xtls-rprx-vision-udp443" is
    /// Xray's client-side form of the same Vision: Xray sends the server plain "xtls-rprx-vision" and only stops
    /// rejecting UDP to port 443 (QUIC) inside the tunnel, which the core never rejects. Other services' keys carry it
    /// (support chat 2026-11-17: «unsupported flow: xtls-rprx-vision-udp443»). As Android ProxyParser.coreFlow.
    static func coreFlow(_ flow: String) -> String {
        flow == "xtls-rprx-vision-udp443" ? "xtls-rprx-vision" : flow
    }

    static func knownFingerprint(_ proxy: ProxyConfig) -> Bool {
        guard let tls = proxy.outbound["tls"] as? [String: Any],
              let utls = tls["utls"] as? [String: Any],
              let fp = utls["fingerprint"] as? String
        else { return true }
        if knownFingerprints.contains(fp.lowercased()) { return true }
        NSLog("[VPN4TV] skipping '\(proxy.tag)': uTLS fingerprint '\(fp)' is not supported")
        return false
    }

    /// A REALITY key the core and Xray take: the public key is 32 bytes in URL-safe
    /// base64 without padding (43 characters), the short id is hex of at most 8
    /// bytes. The core refuses anything else when it sets the server up, and a
    /// start is all or nothing: one such server left a whole key dead («initialize
    /// outbound[3]: invalid public_key», Android report 3UAWQN, 2026-12-25: another
    /// provider's placeholder entry with an empty key). As Android
    /// ProxyParser.usableRealityKey.
    static func usableRealityKey(_ publicKey: String, _ shortId: String) -> Bool {
        publicKey.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil
            && shortId.range(of: "^([0-9a-fA-F]{2}){0,8}$", options: .regularExpression) != nil
    }

    /// The server's public key in Xray's REALITY settings. «password» is Xray's
    /// newer name for it and wins over «publicKey», as in Xray itself
    /// (REALITYConfig.Build): other providers' configs carry either.
    static func xrayRealityPublicKey(_ settings: [String: Any]) -> String {
        let password = settings.str("password")
        return password.isEmpty ? settings.str("publicKey") : password
    }

    /// False for a server whose REALITY settings, its own or its Xray bridge's,
    /// are ones no start survives (see usableRealityKey); it is left out with a
    /// line in the log, and the rest of the key works.
    static func usableReality(_ proxy: ProxyConfig) -> Bool {
        var usable = true
        if let reality = proxy.outbound.obj("tls")?.obj("reality"), reality.bool("enabled") {
            usable = usableRealityKey(reality.str("public_key"), reality.str("short_id"))
        }
        // Xray lowers the case of «security».
        if usable, let stream = proxy.xrayOutbound?.obj("streamSettings"), stream.str("security").lowercased() == "reality" {
            let settings = stream.obj("realitySettings") ?? [:]
            usable = usableRealityKey(xrayRealityPublicKey(settings), settings.str("shortId"))
        }
        if !usable {
            NSLog("[VPN4TV] skipping '\(proxy.tag)': its REALITY key or short id is not one the core takes")
        }
        return usable
    }

    public static func parseSubscription(_ content: String) -> [ProxyConfig] {
        // Not the servers of another provider's key parsed before this one in the same process.
        lastDns = SubscriptionDns(remoteDns: "https://8.8.8.8/dns-query", directDns: directDnsFallback)
        return parseSubscription0(content).map(ServerNames.plain).filter { knownFingerprint($0) && usableReality($0) }
    }

    private static func parseSubscription0(_ content: String) -> [ProxyConfig] {
        // Our own link carries the real payload; everything below works on that.
        let source = decodeVpn4tvLink(content) ?? content
        let trimmed = ProxyURI.bare(source)

        // AmneziaVPN vpn:// as the whole key. In a subscription, one line among others, it is read with them below:
        // taken here it hid every server after it.
        if !trimmed.contains(where: \.isNewline), AmneziaLinks.isVPNLink(trimmed) || looksLikeAmneziaVpn(trimmed) {
            let servers = parseAmneziaVpn(AmneziaLinks.isVPNLink(trimmed) ? trimmed : "vpn://" + trimmed)
            if !servers.isEmpty { return servers }
        }

        // wg-quick / AmneziaWG INI
        if AmneziaLinks.looksLikeWgIni(trimmed) {
            if let c = parseWgIni(trimmed) { return [c] }
            return []
        }

        // JSON config (sing-box or Xray)
        if trimmed.hasPrefix("{"), let json = JSON.object(trimmed) {
            if json["outbounds"] != nil {
                if let inbounds = json.objArr("inbounds") {
                    for ib in inbounds where ib.str("type") == "tun" {
                        // Native sing-box config — passthrough marker
                        return [ProxyConfig(tag: ProxyConfig.singboxPassthroughTag, type: "singbox",
                                            server: "", serverPort: 0, outbound: json)]
                    }
                }
                return parseXrayConfig(json)
            }
        }

        // base64-wrapped subscription, else newline-separated URIs
        // By scalars: «\r\n» is one Character of Swift's, equal to neither of the two, and a list with Windows' line
        // ends came out as one server with all the others in its name.
        return plainList(trimmed).unicodeScalars.split { $0 == "\n" || $0 == "\r" }.compactMap { parse(String($0)) }
    }

    /// The body of a subscription for putting other servers beside it: a list in
    /// base64 is opened first. With a link after it the whole text reads as
    /// links, and the list as one line that is none (2026-12-30).
    static func plainList(_ body: String) -> String {
        tryBase64Subscription(body) ?? body
    }

    private static func tryBase64Subscription(_ input: String) -> String? {
        if input.contains("://") { return nil }
        guard let s = B64.decodeToString(input), s.contains("://") else { return nil }
        return s
    }

    // MARK: - VLESS

    private static func parseVless(_ uri: String) -> ProxyConfig? {
        guard let u = ProxyURI(uri), let uuid = u.user, !uuid.isEmpty, !u.host.isEmpty else { return nil }
        let host = u.host
        let port = u.port > 0 ? u.port : 443
        let name = u.name
        let p = u.query
        let security = p["security"] ?? ""
        let sni = p["sni"] ?? host
        let flow = p["flow"] ?? ""
        let fp = p["fp"] ?? "chrome"
        let alpn = alpnList(p["alpn"])
        let pbk = p["pbk"] ?? ""
        let sid = p["sid"] ?? ""
        let spx = p["spx"] ?? ""
        let transportType = transportName(p["type"])

        if !singboxTransports.contains(transportType) {
            // xhttp/splithttp → xray bridge
            let xrayOb = buildXrayVlessOutbound(tag: name, uuid: uuid, host: host, port: port,
                                                security: security, sni: sni, flow: flow, fp: fp,
                                                pbk: pbk, sid: sid, spx: spx, transportType: transportType, params: p)
            return ProxyConfig(tag: name, type: "vless", server: host, serverPort: port,
                               outbound: [:], xrayOutbound: xrayOb)
        }

        var ob: [String: Any] = [
            "type": "vless", "tag": name, "server": host, "server_port": port,
            "uuid": uuid, "packet_encoding": "xudp",
        ]
        if !flow.isEmpty { ob["flow"] = coreFlow(flow) }
        if security == "tls" || security == "reality" {
            var tls: [String: Any] = ["enabled": true, "server_name": sni]
            if let alpn { tls["alpn"] = alpn }
            if security == "reality" {
                tls["reality"] = ["enabled": true, "public_key": pbk, "short_id": sid]
            }
            tls["utls"] = ["enabled": true, "fingerprint": fp]
            ob["tls"] = tls
        }
        putTransport(&ob, transportType, p)
        return ProxyConfig(tag: name, type: "vless", server: host, serverPort: port, outbound: ob)
    }

    // MARK: - HYSTERIA2

    private static func parseHysteria2(_ uri: String) -> ProxyConfig? {
        guard let u = ProxyURI(uri), let password = u.user, !password.isEmpty, !u.host.isEmpty else { return nil }
        let host = u.host
        let hopPorts = hysteria2HopPorts(u.portText)
        let port = hopPorts?.first?.lowerBound ?? (u.port > 0 ? u.port : 443)
        let name = u.name
        let p = u.query
        let sni = p["sni"] ?? host
        let obfsType = p["obfs"] ?? ""
        let obfsPassword = p["obfs-password"] ?? ""
        let insecure = p["insecure"] == "1"

        var tls: [String: Any] = ["enabled": true, "server_name": sni]
        if insecure { tls["insecure"] = true }
        var ob: [String: Any] = [
            "type": "hysteria2", "tag": name, "server": host,
            "password": password, "tls": tls,
        ]
        if let hopPorts {
            // Port hopping, in the form the backend's node check dials.
            ob["server_ports"] = hopPorts.map { "\($0.lowerBound):\($0.upperBound)" }
            ob["hop_interval"] = "30s"
        } else {
            ob["server_port"] = port
        }
        if !obfsType.isEmpty { ob["obfs"] = ["type": obfsType, "password": obfsPassword] }
        #if os(iOS) || os(tvOS)
            // VPN4TV: the core's hysteria2 windows are 8 MB a stream and 20 MB
            // a connection, which a stalled reader (paused video) can fill inside
            // the 50 MB extension. 2 MB a stream still carries 160 Mbit/s at
            // 100 ms. The macOS extension has no such limit and keeps them.
            ob["stream_receive_window"] = "2MB"
            ob["connection_receive_window"] = "6MB"
        #endif
        return ProxyConfig(tag: name, type: "hysteria2", server: host, serverPort: port, outbound: ob)
    }

    /// The port list a hysteria2 link may carry in place of one port
    /// ("8443,9443,20000-40000"), as ranges for the core's server_ports.
    /// nil for a single port or none, which stays server_port, and for a
    /// malformed list, which the core would reject: such a link keeps the
    /// 443 fallback.
    private static func hysteria2HopPorts(_ spec: String) -> [ClosedRange<Int>]? {
        guard spec.contains(",") || spec.contains("-") else { return nil }
        var ranges: [ClosedRange<Int>] = []
        for entry in spec.split(separator: ",", omittingEmptySubsequences: false) {
            let bounds = entry.split(separator: "-", omittingEmptySubsequences: false)
            guard bounds.count <= 2 else { return nil }
            var ports: [Int] = []
            for bound in bounds {
                guard !bound.isEmpty, bound.allSatisfy({ $0.isASCII && $0.isNumber }),
                      let port = Int(bound), (1 ... 65535).contains(port) else { return nil }
                ports.append(port)
            }
            guard let first = ports.first, let last = ports.last, first <= last else { return nil }
            ranges.append(first ... last)
        }
        return ranges
    }

    // MARK: - TROJAN

    private static func parseTrojan(_ uri: String) -> ProxyConfig? {
        guard let u = ProxyURI(uri), let password = u.user, !password.isEmpty, !u.host.isEmpty else { return nil }
        let host = u.host
        let port = u.port > 0 ? u.port : 443
        let name = u.name
        let p = u.query
        let security = p["security"] ?? "tls"
        let sni = p["sni"] ?? host
        let fp = p["fp"] ?? (security == "reality" ? "chrome" : "")
        let alpn = alpnList(p["alpn"])
        let transportType = transportName(p["type"])

        var ob: [String: Any] = ["type": "trojan", "tag": name, "server": host, "server_port": port, "password": password]
        if security != "none" {
            var tls: [String: Any] = ["enabled": true, "server_name": sni]
            if let alpn { tls["alpn"] = alpn }
            if security == "reality" {
                tls["reality"] = ["enabled": true, "public_key": p["pbk"] ?? "", "short_id": p["sid"] ?? ""]
            }
            if !fp.isEmpty || security == "reality" { tls["utls"] = ["enabled": true, "fingerprint": fp] }
            ob["tls"] = tls
        }
        putTransport(&ob, transportType, p)
        return ProxyConfig(tag: name, type: "trojan", server: host, serverPort: port, outbound: ob)
    }

    // MARK: - NAIVE

    private static func parseNaive(_ uri: String) -> ProxyConfig? {
        let isQuic = uri.hasPrefix("naive+quic://")
        guard let u = ProxyURI(uri), !u.host.isEmpty else { return nil }
        let host = u.host
        let port = u.port > 0 ? u.port : 443
        let name = u.name
        guard let enc = u.rawUser, let sep = enc.firstIndex(of: ":") else { return nil }
        let username = ProxyURI.percentDecode(String(enc[..<sep]))
        let password = ProxyURI.percentDecode(String(enc[enc.index(after: sep)...]))
        if username.isEmpty || password.isEmpty { return nil }
        let sni = u.query["sni"] ?? host

        var ob: [String: Any] = [
            "type": "naive", "tag": name, "server": host, "server_port": port,
            "username": username, "password": password,
            "tls": ["enabled": true, "server_name": sni],
        ]
        if isQuic { ob["quic"] = true }
        // UDP inside the server's own connection, where the link says the server takes it (uot=2, the version of
        // sing-box's protocol). Without a word naive carries TCP only (ConfigGenerator.carriesUdp).
        if let uot = ["1": 1, "2": 2][u.query["uot"] ?? ""] {
            ob["udp_over_tcp"] = ["enabled": true, "version": uot]
        }
        return ProxyConfig(tag: name, type: "naive", server: host, serverPort: port, outbound: ob)
    }

    // MARK: - SHADOWSOCKS

    /// Outline dynamic access key. Nothing is fetched here: the URL travels into
    /// the profile and is resolved before every connect, which is what makes a
    /// rotated server reach the user.
    /// Our own link: `vpn4tv://<base64url>`, optionally with a `#name`. The
    /// payload is whatever the user would otherwise paste — a subscription URL,
    /// server links or a config. Returns nil when this is not our link or the
    /// payload decodes to noise, so callers fall through to normal handling.
    public static func decodeVpn4tvLink(_ content: String) -> String? {
        let trimmed = ProxyURI.bare(content)
        guard trimmed.lowercased().hasPrefix("vpn4tv://") else { return nil }
        let payload = trimmed.dropFirst("vpn4tv://".count).prefix { $0 != "#" }
        guard let decoded = B64.decodeToString(String(payload))?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        // Base64 never fails loudly, so check the result is something usable.
        return decoded.contains("://") || decoded.hasPrefix("{") ? decoded : nil
    }

    private static func parseOutlineDynamicKey(_ uri: String) -> ProxyConfig? {
        guard let u = ProxyURI(uri), !u.host.isEmpty else { return nil }
        var config = ProxyConfig(tag: u.name, type: "shadowsocks", server: u.host, serverPort: 0, outbound: [:])
        config.outlineDynamicUrl = "https://" + uri.prefix { $0 != "#" }.dropFirst("ssconf://".count)
        return config
    }

    private static func parseShadowsocks(_ uri: String) -> ProxyConfig? {
        // ss://BASE64(method:password)@HOST:PORT/?params#NAME (SIP002), ss://method:password@HOST:PORT#NAME with both
        // percent-encoded (SIP022, the 2022 ciphers), or the old ss://BASE64(method:password@HOST:PORT)#NAME
        guard let u = ProxyURI(uri) else { return nil }
        var account: String
        var host = u.host, port = u.port
        if let user = u.user {
            // Base64 knows no «:», so one tells the plain form.
            guard let decoded = user.contains(":") ? user : B64.decodeToString(user) else { return nil }
            account = decoded
        } else {
            let body = uri.dropFirst("ss://".count).prefix { $0 != "#" && $0 != "?" }
            guard let decoded = B64.decodeToString(String(body)), let at = decoded.lastIndex(of: "@"),
                  let (address, portText) = ProxyURI.hostAndPort(String(decoded[decoded.index(after: at)...].prefix { $0 != "/" }))
            else { return nil }
            account = String(decoded[..<at])
            host = address
            port = ProxyURI.portNumber(portText)
        }
        guard let colon = account.firstIndex(of: ":"), !host.isEmpty else { return nil }
        let method = String(account[..<colon])
        let password = String(account[account.index(after: colon)...])
        if port == 0 { port = 443 }

        let tag = u.name.isEmpty ? host : u.name
        let isOutline = !(u.query["prefix"] ?? "").isEmpty || u.query["outline"] == "1"
        if isOutline {
            return ProxyConfig(tag: tag, type: "shadowsocks", server: host, serverPort: port,
                               outbound: [:], outlineUrl: uri)
        }
        let ob: [String: Any] = ["type": "shadowsocks", "tag": tag, "server": host, "server_port": port,
                                 "method": method, "password": password]
        return ProxyConfig(tag: tag, type: "shadowsocks", server: host, serverPort: port, outbound: ob)
    }

    // MARK: - VMESS

    private static func parseVmess(_ uri: String) -> ProxyConfig? {
        // vmess://BASE64_JSON, by some with #NAME behind it
        let parts = uri.dropFirst("vmess://".count).split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        guard let s = B64.decodeToString(String(parts[0])), let j = JSON.object(s) else { return nil }
        let host = j.str("add")
        let port = ProxyURI.portNumber(j.str("port")) > 0 ? ProxyURI.portNumber(j.str("port")) : 443
        let uuid = j.str("id")
        let name = [j.str("ps"), parts.count > 1 ? ProxyURI.decodeName(String(parts[1])) : "", host].first { !$0.isEmpty } ?? ""
        let aid = Int(j.str("aid", "0")) ?? 0
        let security = j.str("scy").isEmpty ? "auto" : j.str("scy")
        let net = transportName(j.str("net"))
        let tls = j.str("tls")
        let sni = j.str("sni", host)
        let fp = j.str("fp")
        let alpn = j.str("alpn")
        let path = j.str("path")
        let headerHost = j.str("host")
        if host.isEmpty || uuid.isEmpty { return nil }

        var ob: [String: Any] = [
            "type": "vmess", "tag": name, "server": host, "server_port": port,
            "uuid": uuid, "security": security, "alter_id": aid,
        ]
        if tls == "tls" {
            var t: [String: Any] = ["enabled": true, "server_name": sni]
            if let alpn = alpnList(alpn) { t["alpn"] = alpn }
            if !fp.isEmpty { t["utls"] = ["enabled": true, "fingerprint": fp] }
            ob["tls"] = t
        }
        var params: [String: String] = [:]
        if !path.isEmpty {
            params["path"] = path
            // v2rayN writes the service of gRPC into «path».
            params["serviceName"] = path
        }
        if !headerHost.isEmpty { params["host"] = headerHost }
        putTransport(&ob, net, params)
        return ProxyConfig(tag: name, type: "vmess", server: host, serverPort: port, outbound: ob)
    }

    // MARK: - AmneziaWG (wg-quick INI / wg:// URI)

    private static func parseWgIni(_ ini: String) -> ProxyConfig? {
        // wg-quick allows a comment behind a value.
        guard let m = try? NSRegularExpression(pattern: "(?im)^[ \\t]*Endpoint[ \\t]*=[ \\t]*(\\S+?):([0-9]+)[ \\t]*(?:#.*)?$"),
              let match = m.firstMatch(in: ini, range: NSRange(ini.startIndex..., in: ini)),
              let hostR = Range(match.range(at: 1), in: ini), let portR = Range(match.range(at: 2), in: ini)
        else { return nil }
        let server = plainAddress(String(ini[hostR]))
        guard let port = Int(ini[portR]) else { return nil }
        var name = server
        if let nm = try? NSRegularExpression(pattern: "(?m)^[ \\t]*#[ \\t]*(\\S.*?)[ \\t]*$"),
           let nmatch = nm.firstMatch(in: ini, range: NSRange(ini.startIndex..., in: ini)),
           let r = Range(nmatch.range(at: 1), in: ini) {
            // 64 characters, counted as the other programs count them: a flag is two.
            name = String(String.UnicodeScalarView(ini[r].unicodeScalars.prefix(64)))
        }
        return ProxyConfig(tag: name, type: "wireguard", server: server, serverPort: port, outbound: [:], awgIni: ini)
    }

    /// An IPv6 address without the brackets somebody put it in.
    private static func plainAddress(_ address: String) -> String {
        address.hasPrefix("[") && address.hasSuffix("]") ? String(address.dropFirst().dropLast()) : address
    }

    private static func parseWgUri(_ uri: String) -> ProxyConfig? {
        guard let u = ProxyURI(uri), !u.host.isEmpty else { return nil }
        let port = u.port > 0 ? u.port : 443
        let name = u.name
        // An empty parameter is none: «Jc = » stops the bridge.
        let p = u.query.filter { !$0.value.isEmpty }
        guard let privateKey = p["private_key"], let peerPub = p["peer_public_key"] else { return nil }
        let localAddr = p["local_address"] ?? "10.0.0.2/32"
        let mtu = p["mtu"] ?? "1420"
        let psk = p["pre_shared_key"]
        let serverHost = plainAddress(p["server"] ?? u.host)
        let givenPort = ProxyURI.portNumber(p["server_port"] ?? "")
        let serverPort = givenPort > 0 ? givenPort : port
        let jc = p["awg_jc"], h1 = p["awg_h1"], h2 = p["awg_h2"], h3 = p["awg_h3"], h4 = p["awg_h4"]
        // «min-max», both or none.
        func pair(_ key: String) -> (String?, String?) {
            let parts = (p[key] ?? "").split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            return parts.count == 2 && !parts.contains("") ? (parts[0], parts[1]) : (nil, nil)
        }
        let (jmin, jmax) = pair("fake_packets")
        let (s1, s2) = pair("fake_packets_size")

        var sb = "# \(name)\n[Interface]\n"
        sb += "PrivateKey = \(privateKey)\n"
        sb += "Address = \(localAddr)\n"
        sb += "DNS = 8.8.8.8, 8.8.4.4\n"
        sb += "MTU = \(mtu)\n"
        if let jc { sb += "Jc = \(jc)\n" }
        if let jmin { sb += "Jmin = \(jmin)\n" }
        if let jmax { sb += "Jmax = \(jmax)\n" }
        if let s1 { sb += "S1 = \(s1)\n" }
        if let s2 { sb += "S2 = \(s2)\n" }
        if let h1 { sb += "H1 = \(h1)\n" }
        if let h2 { sb += "H2 = \(h2)\n" }
        if let h3 { sb += "H3 = \(h3)\n" }
        if let h4 { sb += "H4 = \(h4)\n" }
        sb += "\n[Peer]\n"
        sb += "PublicKey = \(peerPub)\n"
        if let psk, !psk.isEmpty { sb += "PresharedKey = \(psk)\n" }
        sb += "AllowedIPs = 0.0.0.0/0, ::/0\n"
        sb += "Endpoint = \(serverHost.contains(":") ? "[\(serverHost)]" : serverHost):\(serverPort)\n"
        sb += "PersistentKeepalive = 25\n"
        return ProxyConfig(tag: name, type: "wireguard", server: serverHost, serverPort: serverPort, outbound: [:], awgIni: sb)
    }

    /// The body of a vpn:// link pasted without its scheme.
    private static func looksLikeAmneziaVpn(_ text: String) -> Bool {
        if text.contains("://") || text.count < 50 { return false }
        if !text.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "=" }) { return false }
        return text.hasPrefix("AAA")
    }

    /// The servers of a vpn:// link: see AmneziaLinks. Several only from an amnezia-xray container.
    private static func parseAmneziaVpn(_ uri: String) -> [ProxyConfig] {
        switch AmneziaLinks.vpnContent(uri, dns1: directDnsFallback, dns2: directDnsFallback2) {
        case let .config(ini): return parseWgIni(ini).map { [$0] } ?? []
        case let .xray(json, name):
            return parseXrayConfig(json).enumerated().map { index, proxy in
                var named = proxy
                named.tag = index == 0 ? name : "\(name) \(index + 1)"
                return named
            }
        case nil: return []
        }
    }

    // MARK: - Xray JSON config

    /// A DoH address the config takes as it is, with the usual port and path. The
    /// generator keeps the host alone, so one on a port or path of its own never
    /// answered; ours, through the tunnel as well, does. As Android PLAIN_DOH.
    private static let plainDoH = try? NSRegularExpression(pattern: "^https(?:\\+local)?://([^/:?#\\[\\]]+)(?::443)?(?:/(?:dns-query/?)?)?$")

    /// The port of a server in Xray's JSON, a number or a text with one; 443 for
    /// anything that is no port.
    private static func xrayPort(_ server: [String: Any]) -> Int {
        let port = server.int("port", 443)
        return (1 ... 65535).contains(port) ? port : 443
    }

    private static func parseXrayConfig(_ config: [String: Any]) -> [ProxyConfig] {
        guard let outbounds = config.objArr("outbounds") else { return [] }
        var results: [ProxyConfig] = []

        if let dns = config.obj("dns"), let servers = dns.arr("servers"), !servers.isEmpty {
            var remoteDns = "https://8.8.8.8/dns-query"
            var directDns = directDnsFallback
            for case let s as String in servers {
                guard let match = plainDoH?.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let host = Range(match.range(at: 1), in: s) else { continue }
                remoteDns = "https://\(s[host])/dns-query"; break
            }
            for case let s as String in servers where s.range(of: "^\\d+\\.\\d+\\.\\d+\\.\\d+$", options: .regularExpression) != nil {
                directDns = s; break
            }
            lastDns = SubscriptionDns(remoteDns: remoteDns, directDns: directDns)
        }

        for ob in outbounds {
            let proto = ob.str("protocol")
            let tag = ob.str("tag").isEmpty ? proto : ob.str("tag")
            guard let settings = ob.obj("settings") else { continue }
            let stream = ob.obj("streamSettings")

            if let stream {
                let network = transportName(stream.str("network"))
                if !singboxTransports.contains(network) {
                    guard let server = extractXrayServer(ob) else { continue }
                    let port = extractXrayPort(ob)
                    let xhttpPath = stream.obj("xhttpSettings")?.str("path") ?? ""
                    if !isXrayUrlSafe(server, xhttpPath) { continue }
                    results.append(ProxyConfig(tag: tag, type: proto, server: server, serverPort: port,
                                               outbound: [:], xrayOutbound: ob))
                    continue
                }
            }

            switch proto {
            case "vless", "vmess":
                guard let vnext = settings.objArr("vnext")?.first else { continue }
                let server = plainAddress(vnext.str("address"))
                let port = xrayPort(vnext)
                guard let user = vnext.objArr("users")?.first else { continue }
                let uuid = user.str("id")
                let flow = user.str("flow")
                var sb: [String: Any] = ["type": proto, "tag": tag, "server": server, "server_port": port]
                if proto == "vless" {
                    sb["uuid"] = uuid
                    if !flow.isEmpty { sb["flow"] = coreFlow(flow) }
                    sb["packet_encoding"] = "xudp"
                } else {
                    sb["uuid"] = uuid
                    sb["security"] = user.str("security").isEmpty ? "auto" : user.str("security")
                    sb["alter_id"] = user.int("alterId", 0)
                }
                if let stream { putXrayTls(&sb, stream); putXrayTransport(&sb, stream) }
                results.append(ProxyConfig(tag: tag, type: proto, server: server, serverPort: port, outbound: sb))
            case "trojan":
                guard let srv = settings.objArr("servers")?.first else { continue }
                let server = plainAddress(srv.str("address")); let port = xrayPort(srv); let password = srv.str("password")
                var sb: [String: Any] = ["type": "trojan", "tag": tag, "server": server, "server_port": port, "password": password]
                if let stream { putXrayTls(&sb, stream); putXrayTransport(&sb, stream) }
                results.append(ProxyConfig(tag: tag, type: "trojan", server: server, serverPort: port, outbound: sb))
            case "shadowsocks":
                guard let srv = settings.objArr("servers")?.first else { continue }
                let server = plainAddress(srv.str("address")); let port = xrayPort(srv)
                let method = srv.str("method"); let password = srv.str("password")
                let sb: [String: Any] = ["type": "shadowsocks", "tag": tag, "server": server, "server_port": port, "method": method, "password": password]
                results.append(ProxyConfig(tag: tag, type: "shadowsocks", server: server, serverPort: port, outbound: sb))
            default: break
            }
        }
        return results
    }

    // MARK: - Xray helpers

    private static func buildXrayVlessOutbound(tag: String, uuid: String, host: String, port: Int,
                                               security: String, sni: String, flow: String, fp: String,
                                               pbk: String, sid: String, spx: String, transportType: String,
                                               params: [String: String]) -> [String: Any] {
        // Xray's own encryption of VLESS; other words («auto») it refuses, and the server works without.
        let encryption = params["encryption"] ?? ""
        var user: [String: Any] = ["id": uuid, "encryption": encryption.hasPrefix("mlkem768x25519plus.") ? encryption : "none"]
        if !flow.isEmpty { user["flow"] = flow }
        var stream: [String: Any] = ["network": transportType]
        if security == "tls" {
            stream["security"] = "tls"
            stream["tlsSettings"] = ["serverName": sni, "fingerprint": fp]
        } else if security == "reality" {
            stream["security"] = "reality"
            var rs: [String: Any] = ["serverName": sni, "fingerprint": fp, "publicKey": pbk, "shortId": sid]
            if !spx.isEmpty { rs["spiderX"] = spx }
            stream["realitySettings"] = rs
        }
        if transportType == "xhttp" || transportType == "splithttp" {
            var xs: [String: Any] = [:]
            if let v = params["path"] { xs["path"] = v }
            if let v = params["host"] { xs["host"] = v }
            if let v = params["mode"] { xs["mode"] = v }
            // `extra` carries the rest of the transport settings — xmux above all.
            // xray-core unmarshals it into the transport config itself and then
            // re-applies host/path/mode, so it is passed through as an object.
            if let raw = params["extra"], let data = raw.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                xs["extra"] = parsed
            }
            stream["xhttpSettings"] = xs
        }
        return [
            "tag": tag, "protocol": "vless",
            "settings": ["vnext": [["address": host, "port": port, "users": [user]]]],
            "streamSettings": stream,
        ]
    }

    private static func extractXrayServer(_ ob: [String: Any]) -> String? {
        guard let settings = ob.obj("settings") else { return nil }
        if let v = settings.objArr("vnext")?.first { let a = plainAddress(v.str("address")); return a.isEmpty ? nil : a }
        if let v = settings.objArr("servers")?.first { let a = plainAddress(v.str("address")); return a.isEmpty ? nil : a }
        return nil
    }
    private static func extractXrayPort(_ ob: [String: Any]) -> Int {
        guard let settings = ob.obj("settings") else { return 443 }
        if let v = settings.objArr("vnext")?.first { return xrayPort(v) }
        if let v = settings.objArr("servers")?.first { return xrayPort(v) }
        return 443
    }
    private static func isXrayUrlSafe(_ host: String, _ path: String) -> Bool {
        if host.trimmingCharacters(in: .whitespaces).isEmpty { return false }
        let unsafe: (String) -> Bool = { s in s.unicodeScalars.contains { $0.properties.isWhitespace || $0.value < 0x20 || $0.value == 0x7f } }
        if unsafe(host) || unsafe(path) { return false }
        if !path.isEmpty && !path.hasPrefix("/") { return false }
        return true
    }

    private static func putXrayTls(_ obj: inout [String: Any], _ stream: [String: Any]) {
        // Xray takes the word in any case.
        switch stream.str("security").lowercased() {
        case "tls":
            let tls = stream.obj("tlsSettings") ?? [:]
            var t: [String: Any] = ["enabled": true, "server_name": tls.str("serverName")]
            if tls.bool("allowInsecure") { t["insecure"] = true }
            let fp = tls.str("fingerprint")
            if !fp.isEmpty { t["utls"] = ["enabled": true, "fingerprint": fp] }
            if let alpn = tls.arr("alpn"), !alpn.isEmpty { t["alpn"] = alpn }
            obj["tls"] = t
        case "reality":
            let r = stream.obj("realitySettings") ?? [:]
            var t: [String: Any] = ["enabled": true, "server_name": r.str("serverName")]
            t["reality"] = ["enabled": true, "public_key": xrayRealityPublicKey(r), "short_id": r.str("shortId")]
            let fp = r.str("fingerprint", "chrome")
            t["utls"] = ["enabled": true, "fingerprint": fp]
            obj["tls"] = t
        default: break
        }
    }

    private static func putXrayTransport(_ obj: inout [String: Any], _ stream: [String: Any]) {
        switch transportName(stream.str("network")) {
        case "ws":
            guard let ws = stream.obj("wsSettings") else { return }
            var t: [String: Any] = ["type": "ws"]
            let path = ws.str("path"); if !path.isEmpty { t["path"] = path }
            // «host» is Xray's newer place for it and wins over the header, as in Xray itself.
            let hh = ws.str("host").isEmpty ? ws.obj("headers")?.str("Host") ?? "" : ws.str("host")
            if !hh.isEmpty { t["headers"] = ["Host": hh] }
            obj["transport"] = t
        case "grpc":
            guard let grpc = stream.obj("grpcSettings") else { return }
            var t: [String: Any] = ["type": "grpc"]
            let sn = grpc.str("serviceName"); if !sn.isEmpty { t["service_name"] = sn }
            obj["transport"] = t
        case "xhttp", "splithttp":
            guard let xhttp = stream.obj("xhttpSettings") ?? stream.obj("xHTTPSettings") ?? stream.obj("splithttpSettings") else { return }
            var t: [String: Any] = ["type": "xhttp"]
            for k in ["path", "host", "mode"] { let v = xhttp.str(k); if !v.isEmpty { t[k] = v } }
            obj["transport"] = t
        case "httpupgrade":
            guard let hu = stream.obj("httpupgradeSettings") else { return }
            var t: [String: Any] = ["type": "httpupgrade"]
            for k in ["path", "host"] { let v = hu.str(k); if !v.isEmpty { t[k] = v } }
            obj["transport"] = t
        case "h2", "http":
            guard let h2 = stream.obj("httpSettings") else { return }
            var t: [String: Any] = ["type": "http"]
            let path = h2.str("path"); if !path.isEmpty { t["path"] = path }
            if let host = h2.arr("host") { t["host"] = host }
            obj["transport"] = t
        default: break
        }
    }

    // MARK: - transport (URI)

    private static func putTransport(_ obj: inout [String: Any], _ type: String, _ given: [String: String]) {
        // An empty value is none: an empty Host header is refused by the server behind it.
        let params = given.filter { !$0.value.isEmpty }
        switch type {
        case "ws":
            var t: [String: Any] = ["type": "ws"]
            if let h = params["host"] { t["headers"] = ["Host": h] }
            if let p = params["path"] { t["path"] = p }
            obj["transport"] = t
        case "grpc":
            var t: [String: Any] = ["type": "grpc"]
            if let s = params["serviceName"] { t["service_name"] = s }
            obj["transport"] = t
        case "http", "h2":
            var t: [String: Any] = ["type": "http"]
            if let h = params["host"] { t["host"] = [h] }
            if let p = params["path"] { t["path"] = p }
            obj["transport"] = t
        case "httpupgrade":
            var t: [String: Any] = ["type": "httpupgrade"]
            if let h = params["host"] { t["host"] = h }
            if let p = params["path"] { t["path"] = p }
            obj["transport"] = t
        case "xhttp", "splithttp":
            var t: [String: Any] = ["type": "xhttp"]
            if let h = params["host"] { t["host"] = h }
            if let p = params["path"] { t["path"] = p }
            if let m = params["mode"] { t["mode"] = m }
            obj["transport"] = t
        default: break
        }
    }
}
