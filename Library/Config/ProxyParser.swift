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
    private static let singboxTransports: Set<String> = ["tcp", "raw", "ws", "websocket", "grpc", "http", "h2", "httpupgrade", "quic"]

    // MARK: - dispatch

    static func parse(_ line: String) -> ProxyConfig? {
        guard let proxy = parseAny(line).map(ServerNames.plain), usableReality(proxy) else { return nil }
        return proxy
    }

    private static func parseAny(_ line: String) -> ProxyConfig? {
        let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty || t.hasPrefix("#") || t.hasPrefix("//") { return nil }
        if t.hasPrefix("vless://") { return parseVless(t) }
        if t.hasPrefix("vmess://") { return parseVmess(t) }
        if t.hasPrefix("hysteria2://") || t.hasPrefix("hy2://") { return parseHysteria2(t) }
        if t.hasPrefix("trojan://") { return parseTrojan(t) }
        if t.hasPrefix("ss://") { return parseShadowsocks(t) }
        if t.hasPrefix("ssconf://") { return parseOutlineDynamicKey(t) }
        if t.hasPrefix("naive+https://") || t.hasPrefix("naive+quic://") { return parseNaive(t) }
        if t.hasPrefix("wg://") { return parseWgUri(t) }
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
        parseSubscription0(content).map(ServerNames.plain).filter { knownFingerprint($0) && usableReality($0) }
    }

    private static func parseSubscription0(_ content: String) -> [ProxyConfig] {
        // Our own link carries the real payload; everything below works on that.
        let source = decodeVpn4tvLink(content) ?? content
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)

        // AmneziaVPN vpn:// (base64url + 4-byte length + zlib JSON). Legacy path —
        // the bot now forwards wg:// verbatim. TODO: port zlib inflate (Compression).
        if trimmed.hasPrefix("vpn://") || looksLikeAmneziaVpn(trimmed) {
            let r = parseAmneziaVpn(trimmed.hasPrefix("vpn://") ? String(trimmed.dropFirst(6)) : trimmed)
            if !r.isEmpty { return r }
        }

        // wg-quick / AmneziaWG INI
        if looksLikeWgIni(trimmed) {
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
        let decoded = tryBase64Subscription(source) ?? source
        return decoded.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).compactMap { parse(String($0)) }
    }

    /// The body of a subscription for putting other servers beside it: a list in
    /// base64 is opened first. With a link after it the whole text reads as
    /// links, and the list as one line that is none (2026-12-30).
    static func plainList(_ body: String) -> String {
        tryBase64Subscription(body) ?? body
    }

    private static func tryBase64Subscription(_ input: String) -> String? {
        let t = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.contains("://") { return nil }
        guard let s = B64.decodeToString(t), s.contains("://") else { return nil }
        return s
    }

    // MARK: - VLESS

    private static func parseVless(_ uri: String) -> ProxyConfig? {
        guard let u = ProxyURI.parse(uri), let uuid = u.userInfo, let host = u.host else { return nil }
        let port = u.port > 0 ? u.port : 443
        let name = u.fragment ?? host
        let p = u.query
        let security = p["security"] ?? ""
        let sni = p["sni"] ?? host
        let flow = p["flow"] ?? ""
        let fp = p["fp"] ?? "chrome"
        let alpn = p["alpn"]?.split(separator: ",").map(String.init)
        let pbk = p["pbk"] ?? ""
        let sid = p["sid"] ?? ""
        let spx = p["spx"] ?? ""
        let transportType = p["type"] ?? "tcp"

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
        let normalized = uri.replacingOccurrences(of: "hy2://", with: "hysteria2://")
        guard let u = ProxyURI.parse(normalized), let password = u.userInfo, let host = u.host else { return nil }
        let hopPorts = u.portSpec.flatMap(hysteria2HopPorts)
        let port = hopPorts?.first?.lowerBound ?? hysteria2SinglePort(u.portSpec) ?? 443
        let name = u.fragment ?? host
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

    /// A single port as the link writes it: ASCII digits in 1...65535, the same
    /// rule as each hop entry. Anything else (65536, +8443) keeps the 443
    /// fallback, as on Android and the desktop, instead of a server_port the
    /// core rejects together with the whole subscription.
    private static func hysteria2SinglePort(_ spec: String?) -> Int? {
        guard let spec, !spec.isEmpty, spec.allSatisfy({ $0.isASCII && $0.isNumber }),
              let port = Int(spec), (1 ... 65535).contains(port) else { return nil }
        return port
    }

    // MARK: - TROJAN

    private static func parseTrojan(_ uri: String) -> ProxyConfig? {
        guard let u = ProxyURI.parse(uri), let password = u.userInfo, let host = u.host else { return nil }
        let port = u.port > 0 ? u.port : 443
        let name = u.fragment ?? host
        let p = u.query
        let security = p["security"] ?? "tls"
        let sni = p["sni"] ?? host
        let fp = p["fp"] ?? ""
        let alpn = p["alpn"]?.split(separator: ",").map(String.init)
        let transportType = p["type"] ?? "tcp"

        var ob: [String: Any] = ["type": "trojan", "tag": name, "server": host, "server_port": port, "password": password]
        if security != "none" {
            var tls: [String: Any] = ["enabled": true, "server_name": sni]
            if let alpn { tls["alpn"] = alpn }
            if !fp.isEmpty { tls["utls"] = ["enabled": true, "fingerprint": fp] }
            ob["tls"] = tls
        }
        putTransport(&ob, transportType, p)
        return ProxyConfig(tag: name, type: "trojan", server: host, serverPort: port, outbound: ob)
    }

    // MARK: - NAIVE

    private static func parseNaive(_ uri: String) -> ProxyConfig? {
        let isQuic = uri.hasPrefix("naive+quic://")
        let normalized = String(uri.dropFirst("naive+".count))
        guard let u = ProxyURI.parse(normalized), let host = u.host else { return nil }
        let port = u.port > 0 ? u.port : 443
        let name = u.fragment ?? host
        guard let enc = u.userInfoEncoded, let sep = enc.firstIndex(of: ":") else { return nil }
        let username = String(enc[enc.startIndex..<sep]).removingPercentEncoding ?? ""
        let password = String(enc[enc.index(after: sep)...]).removingPercentEncoding ?? ""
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
        if let uot = u.query["uot"].flatMap(Int.init), (1 ... 2).contains(uot) {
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
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("vpn4tv://") else { return nil }
        var payload = String(trimmed.dropFirst("vpn4tv://".count))
        if let hash = payload.firstIndex(of: "#") { payload = String(payload[payload.startIndex ..< hash]) }
        payload = payload.trimmingCharacters(in: .whitespaces)
        guard !payload.isEmpty else { return nil }
        var base64 = payload.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let data = Data(base64Encoded: base64),
              let decoded = String(data: data, encoding: .utf8)?
              .trimmingCharacters(in: .whitespacesAndNewlines)
        else { return nil }
        // Base64 never fails loudly, so check the result is something usable.
        return decoded.contains("://") || decoded.hasPrefix("{") ? decoded : nil
    }

    private static func parseOutlineDynamicKey(_ uri: String) -> ProxyConfig? {
        let withoutFragment = uri.split(separator: "#", maxSplits: 1).first.map(String.init) ?? uri
        let httpsURL = "https://" + withoutFragment.replacingOccurrences(of: "ssconf://", with: "")
        guard let host = URL(string: httpsURL)?.host, !host.isEmpty else { return nil }
        let fragment = uri.split(separator: "#", maxSplits: 1).dropFirst().first.map(String.init)
        let tag = fragment?.removingPercentEncoding ?? host
        var config = ProxyConfig(tag: tag.isEmpty ? host : tag, type: "shadowsocks", server: host, serverPort: 0, outbound: [:])
        config.outlineDynamicUrl = httpsURL
        return config
    }

    private static func parseShadowsocks(_ uri: String) -> ProxyConfig? {
        let withoutScheme = String(uri.dropFirst("ss://".count))
        let fragIdx = withoutScheme.lastIndex(of: "#")
        let name: String = fragIdx.map { String(withoutScheme[withoutScheme.index(after: $0)...]).removingPercentEncoding ?? "" } ?? ""
        let mainPart = fragIdx.map { String(withoutScheme[withoutScheme.startIndex..<$0]) } ?? withoutScheme

        var method = "", password = "", host = "", port = 443
        var ssParams: [String: String] = [:]

        if let atIdx = mainPart.lastIndex(of: "@") {
            let userInfo = String(mainPart[mainPart.startIndex..<atIdx])
            var serverPart = String(mainPart[mainPart.index(after: atIdx)...])
            if let qIdx = serverPart.firstIndex(of: "?") {
                let query = String(serverPart[serverPart.index(after: qIdx)...])
                serverPart = String(serverPart[serverPart.startIndex..<qIdx])
                while serverPart.hasSuffix("/") { serverPart.removeLast() }
                for pair in query.split(separator: "&") {
                    let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                    let k = String(kv[0]).removingPercentEncoding ?? String(kv[0])
                    let v = kv.count > 1 ? (String(kv[1]).removingPercentEncoding ?? String(kv[1])) : ""
                    ssParams[k] = v
                }
            }
            let decoded = B64.decodeToString(userInfo) ?? userInfo
            guard let colon = decoded.firstIndex(of: ":") else { return nil }
            method = String(decoded[decoded.startIndex..<colon])
            password = String(decoded[decoded.index(after: colon)...])
            guard let (h, p) = ProxyURI.splitHostPort(serverPart) else { return nil }
            host = h; port = p > 0 ? p : 443
        } else {
            guard let decoded = B64.decodeToString(mainPart), let atIdx2 = decoded.lastIndex(of: "@"),
                  let colon = decoded.firstIndex(of: ":") else { return nil }
            method = String(decoded[decoded.startIndex..<colon])
            password = String(decoded[decoded.index(after: colon)..<atIdx2])
            guard let (h, p) = ProxyURI.splitHostPort(String(decoded[decoded.index(after: atIdx2)...])) else { return nil }
            host = h; port = p > 0 ? p : 443
        }

        let tag = name.isEmpty ? host : name
        let isOutline = !(ssParams["prefix"] ?? "").isEmpty || ssParams["outline"] == "1"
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
        let encoded = String(uri.dropFirst("vmess://".count))
        guard let s = B64.decodeToString(encoded), let j = JSON.object(s) else { return nil }
        let host = j.str("add")
        let port = Int(j.str("port", "443")) ?? 443
        let uuid = j.str("id")
        let name = j.str("ps", host)
        let aid = Int(j.str("aid", "0")) ?? 0
        let security = j.str("scy", "auto")
        let net = j.str("net", "tcp")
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
            if !alpn.isEmpty { t["alpn"] = alpn.split(separator: ",").map(String.init) }
            if !fp.isEmpty { t["utls"] = ["enabled": true, "fingerprint": fp] }
            ob["tls"] = t
        }
        var params: [String: String] = [:]
        if !path.isEmpty { params["path"] = path }
        if !headerHost.isEmpty { params["host"] = headerHost }
        let htype = j.str("type")
        if !htype.isEmpty && htype != "none" { params["headerType"] = htype }
        putTransport(&ob, net, params)
        return ProxyConfig(tag: name, type: "vmess", server: host, serverPort: port, outbound: ob)
    }

    // MARK: - AmneziaWG (wg-quick INI / wg:// URI)

    private static func looksLikeWgIni(_ text: String) -> Bool {
        let low = text.lowercased()
        guard low.contains("[interface]"), low.contains("privatekey") else { return false }
        return low.contains("[peer]") || low.contains("publickey")
    }

    private static func parseWgIni(_ ini: String) -> ProxyConfig? {
        guard let m = try? NSRegularExpression(pattern: "(?im)^\\s*Endpoint\\s*=\\s*(\\S+?):(\\d+)\\s*$"),
              let match = m.firstMatch(in: ini, range: NSRange(ini.startIndex..., in: ini)),
              let hostR = Range(match.range(at: 1), in: ini), let portR = Range(match.range(at: 2), in: ini)
        else { return nil }
        let server = String(ini[hostR])
        guard let port = Int(ini[portR]) else { return nil }
        var name = server
        if let nm = try? NSRegularExpression(pattern: "(?im)^\\s*#\\s*(.+?)\\s*$"),
           let nmatch = nm.firstMatch(in: ini, range: NSRange(ini.startIndex..., in: ini)),
           let r = Range(nmatch.range(at: 1), in: ini) {
            name = String(ini[r].prefix(64))
        }
        return ProxyConfig(tag: name, type: "wireguard", server: server, serverPort: port, outbound: [:], awgIni: ini)
    }

    private static func parseWgUri(_ uri: String) -> ProxyConfig? {
        guard let u = ProxyURI.parse(uri), let host = u.host else { return nil }
        let port = u.port > 0 ? u.port : 443
        let name = u.fragment ?? host
        let p = u.query
        guard let privateKey = p["private_key"], let peerPub = p["peer_public_key"] else { return nil }
        let localAddr = p["local_address"] ?? "10.0.0.2/32"
        let mtu = p["mtu"] ?? "1420"
        let psk = p["pre_shared_key"]
        let serverHost = p["server"] ?? host
        let serverPort = p["server_port"].flatMap { Int($0) } ?? port
        let jc = p["awg_jc"], h1 = p["awg_h1"], h2 = p["awg_h2"], h3 = p["awg_h3"], h4 = p["awg_h4"]
        let fp = p["fake_packets"]?.split(separator: "-").map(String.init)
        let jmin = (fp?.count == 2) ? fp?[0] : nil
        let jmax = (fp?.count == 2) ? fp?[1] : nil
        let fps = p["fake_packets_size"]?.split(separator: "-").map(String.init)
        let s1 = (fps?.count == 2) ? fps?[0] : nil
        let s2 = (fps?.count == 2) ? fps?[1] : nil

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
        sb += "Endpoint = \(serverHost):\(serverPort)\n"
        sb += "PersistentKeepalive = 25\n"
        return ProxyConfig(tag: name, type: "wireguard", server: serverHost, serverPort: serverPort, outbound: [:], awgIni: sb)
    }

    // AmneziaVPN vpn:// : base64url(4-byte big-endian length + zlib JSON) with
    // nested containers[].awg.last_config (wg-quick INI) or .xray.last_config.
    private static func looksLikeAmneziaVpn(_ text: String) -> Bool {
        if text.contains("://") || text.count < 50 { return false }
        if !text.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "=" }) { return false }
        return text.hasPrefix("AAA")
    }

    private static func parseAmneziaVpn(_ body: String) -> [ProxyConfig] {
        guard let bytes = B64.decode(body), bytes.count >= 5 else { return [] }
        let b = [UInt8](bytes.prefix(4))
        let expectedLen = (Int(b[0]) << 24) | (Int(b[1]) << 16) | (Int(b[2]) << 8) | Int(b[3])
        if expectedLen <= 0 || expectedLen > 16 * 1024 * 1024 { return [] }
        guard let inflated = Zlib.inflate(bytes.subdata(in: 4 ..< bytes.count), expectedSize: expectedLen),
              let s = String(data: inflated, encoding: .utf8), let root = JSON.object(s),
              let containers = root.objArr("containers"), !containers.isEmpty else { return [] }
        let dns1 = root.str("dns1", directDnsFallback)
        let dns2 = root.str("dns2", directDnsFallback2)
        let description = { () -> String in
            let d = root.str("description"); return d.isEmpty ? root.str("hostName", "AmneziaVPN") : d
        }()
        // Prefer wg/awg with an embedded INI.
        for c in containers {
            guard let wg = c.obj("awg") ?? c.obj("wg") else { continue }
            let lastRaw = wg.str("last_config"); if lastRaw.isEmpty { continue }
            guard let lastConfig = JSON.object(lastRaw) else { continue }
            var ini = lastConfig.str("config"); if ini.isEmpty { continue }
            ini = ini.replacingOccurrences(of: "$PRIMARY_DNS", with: dns1)
                     .replacingOccurrences(of: "$SECONDARY_DNS", with: dns2)
            if let cfg = parseWgIni("# \(description)\n\(ini)") { return [cfg] }
            return []
        }
        // Fallback: amnezia-xray container carries a full Xray JSON.
        for c in containers {
            guard let xray = c.obj("xray") else { continue }
            let lastRaw = xray.str("last_config"); if lastRaw.isEmpty { continue }
            guard let xrayJson = JSON.object(lastRaw) else { continue }
            let results = parseXrayConfig(xrayJson)
            if !results.isEmpty {
                if description.isEmpty { return results }
                return results.enumerated().map { i, p in
                    var pp = p; pp.tag = i == 0 ? description : "\(description) \(i + 1)"; return pp
                }
            }
        }
        return []
    }

    // MARK: - Xray JSON config

    private static func parseXrayConfig(_ config: [String: Any]) -> [ProxyConfig] {
        guard let outbounds = config.objArr("outbounds") else { return [] }
        var results: [ProxyConfig] = []

        if let dns = config.obj("dns"), let servers = dns.arr("servers"), !servers.isEmpty {
            var remoteDns = "https://8.8.8.8/dns-query"
            var directDns = directDnsFallback
            for case let s as String in servers where s.hasPrefix("https://") || s.hasPrefix("https+local://") {
                remoteDns = s.replacingOccurrences(of: "https+local://", with: "https://"); break
            }
            for case let s as String in servers where s.range(of: "^\\d+\\.\\d+\\.\\d+\\.\\d+$", options: .regularExpression) != nil {
                directDns = s; break
            }
            lastDns = SubscriptionDns(remoteDns: remoteDns, directDns: directDns)
        }

        for ob in outbounds {
            let proto = ob.str("protocol")
            let tag = ob.str("tag", proto)
            guard let settings = ob.obj("settings") else { continue }
            let stream = ob.obj("streamSettings")

            if let stream {
                let network = stream.str("network", "tcp")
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
                let server = vnext.str("address")
                let port = vnext.int("port", 443)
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
                    sb["security"] = user.str("security", "auto")
                    sb["alter_id"] = user.int("alterId", 0)
                }
                if let stream { putXrayTls(&sb, stream); putXrayTransport(&sb, stream) }
                results.append(ProxyConfig(tag: tag, type: proto, server: server, serverPort: port, outbound: sb))
            case "trojan":
                guard let srv = settings.objArr("servers")?.first else { continue }
                let server = srv.str("address"); let port = srv.int("port", 443); let password = srv.str("password")
                var sb: [String: Any] = ["type": "trojan", "tag": tag, "server": server, "server_port": port, "password": password]
                if let stream { putXrayTls(&sb, stream); putXrayTransport(&sb, stream) }
                results.append(ProxyConfig(tag: tag, type: "trojan", server: server, serverPort: port, outbound: sb))
            case "shadowsocks":
                guard let srv = settings.objArr("servers")?.first else { continue }
                let server = srv.str("address"); let port = srv.int("port", 443)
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
        var user: [String: Any] = ["id": uuid, "encryption": "none"]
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
        if let v = settings.objArr("vnext")?.first { let a = v.str("address"); return a.isEmpty ? nil : a }
        if let v = settings.objArr("servers")?.first { let a = v.str("address"); return a.isEmpty ? nil : a }
        return nil
    }
    private static func extractXrayPort(_ ob: [String: Any]) -> Int {
        guard let settings = ob.obj("settings") else { return 443 }
        if let v = settings.objArr("vnext")?.first { return v.int("port", 443) }
        if let v = settings.objArr("servers")?.first { return v.int("port", 443) }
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
        switch stream.str("security") {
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
        switch stream.str("network", "tcp") {
        case "ws":
            guard let ws = stream.obj("wsSettings") else { return }
            var t: [String: Any] = ["type": "ws"]
            let path = ws.str("path"); if !path.isEmpty { t["path"] = path }
            if let hh = ws.obj("headers")?.str("Host"), !hh.isEmpty { t["headers"] = ["Host": hh] }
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
        case "h2":
            guard let h2 = stream.obj("httpSettings") else { return }
            var t: [String: Any] = ["type": "http"]
            let path = h2.str("path"); if !path.isEmpty { t["path"] = path }
            if let host = h2.arr("host") { t["host"] = host }
            obj["transport"] = t
        default: break
        }
    }

    // MARK: - transport (URI)

    private static func putTransport(_ obj: inout [String: Any], _ type: String, _ params: [String: String]) {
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
