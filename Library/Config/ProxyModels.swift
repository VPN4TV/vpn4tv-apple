import Foundation

// VPN4TV: Swift port of the Android config converter
// (com.vpn4tv.app.converter.ProxyParser / ConfigGenerator). The backend is
// format-agnostic — it returns proxy URIs, Xray JSON, sing-box JSON, base64, or
// an AmneziaVPN blob — and the CLIENT normalizes everything to a sing-box config.
// Bridge transports (xhttp/splithttp via xray, Outline-SIP002, AmneziaWG) are
// NOT Android-only: they are compiled into our libbox and exported to Apple
// (LibboxStartXrayInstance / LibboxStartOutlineBridge / LibboxStartWireproxyBridge),
// so they must be started from the NE extension (ExtensionProvider), with sing-box
// reaching them over loopback SOCKS. See .vpn4tv/PORT_PLAN.md (WP-CFG).

/// A single parsed proxy. `outbound` is a sing-box outbound object; for bridge
/// transports it is replaced by ConfigGenerator with a socks→loopback outbound
/// and the original bridge payload is carried in one of the sidecar fields.
public struct ProxyConfig {
    var tag: String
    /// "vless", "vmess", "hysteria2", "trojan", "shadowsocks", "singbox" (passthrough marker)
    let type: String
    /// VPN4TV: cleaned after the link was read (ServerNames).
    var server: String
    let serverPort: Int
    /// Full sing-box outbound JSON (mutable — ConfigGenerator rewrites bridge cases).
    var outbound: [String: Any]

    /// Xray-only transport (xhttp/splithttp): original xray outbound JSON, run
    /// verbatim by the embedded xray-core via LibboxStartXrayInstance.
    var xrayOutbound: [String: Any]? = nil
    /// Outline-style Shadowsocks (SIP002 prefix): original ss:// URL, dialed by
    /// outline-sdk via LibboxStartOutlineBridge.
    var outlineUrl: String? = nil
    /// Outline dynamic access key (ssconf://), kept as the https:// URL. Never
    /// resolved at import — the provider rotates servers behind it, so the key
    /// is fetched before every connect.
    var outlineDynamicUrl: String? = nil
    /// AmneziaWG (awg 2.0): wg-quick INI, run by wireproxy-awg via
    /// LibboxStartWireproxyBridge.
    var awgIni: String? = nil
    /// olcRTC link (olcrtc://): TCP over a WebRTC "call" on a whitelisted
    /// meeting service, run by LibboxStartOlcrtcBridge. The core parses the
    /// link itself; the app only carries it.
    var olcrtcUrl: String? = nil
    /// TrustTunnel link (tt://?<base64url TLV>), without the label: run by the
    /// TrustTunnel client inside the extension (VPN4TVTrustTunnel), which decodes
    /// it on the device. The app only carries it.
    var ttUrl: String? = nil
}

/// DNS extracted from a subscription (Xray JSON path). remoteDns detours THROUGH
/// the tunnel (exits abroad, so Google DoH is fine); directDns resolves OUTSIDE
/// the tunnel and must survive RKN — it comes from DnsProviders (Quad9-first).
struct SubscriptionDns {
    var remoteDns: String = "https://8.8.8.8/dns-query"
    var directDns: String = "" // set from DnsProviders.udpCandidates.first at parse time
}

/// Result of ConfigGenerator.generateFull: the sing-box config plus optional
/// sidecar bridge configs (nil when that bridge is unused).
public struct GeneratedConfig {
    public let singbox: String
    public let xrayJSON: String?
    public let outlineJSON: String?
    public let wireproxyJSON: String?
    public let olcrtcJSON: String?
    public let ttJSON: String?

    public init(singbox: String, xrayJSON: String?, outlineJSON: String?, wireproxyJSON: String?, olcrtcJSON: String? = nil, ttJSON: String? = nil) {
        self.singbox = singbox
        self.xrayJSON = xrayJSON
        self.outlineJSON = outlineJSON
        self.wireproxyJSON = wireproxyJSON
        self.olcrtcJSON = olcrtcJSON
        self.ttJSON = ttJSON
    }
}

extension ProxyConfig {
    static let singboxPassthroughTag = "_singbox_passthrough_"
}
