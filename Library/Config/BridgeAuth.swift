import Foundation
import Security

/// VPN4TV: username and password for the local SOCKS5 inbounds of the bridges
/// (xray, outline, wireproxy, olcrtc). Port of BridgeAuth.kt (Android 5.3.0).
///
/// The bridges listen on loopback, and on iOS, tvOS and macOS the loopback is
/// open to every process on the device. Without a password any app can connect
/// to a bridge, go out through our server and learn its address: the "local
/// proxy" leak (runetfreedom, 2026-04). So every bridge inbound requires this
/// pair, and every socks outbound sing-box aims at a bridge carries it.
///
/// Applied in memory when the extension starts the service: the profile and the
/// sidecars the app passes stay as they are. One random pair per extension
/// process: the bridges outlive a reload (see BridgeOrchestrator.sync), so the
/// pair has to as well. UDP never travels as SOCKS5 UDP that a password cannot
/// cover: the Outline and AmneziaWG bridges take it inside the TCP connection (UDP
/// over TCP), the xray bridge inside its VLESS connection (XUDP), whose client id
/// is the per-process uuid; olcRTC carries none.
enum BridgeAuth {
    static let username = randomHex(8)
    static let password = randomHex(24)

    /// What the generators write where the xray bridge's VLESS client id goes.
    static let uuidPlaceholder = "00000000-0000-0000-0000-000000000000"
    /// The xray bridge's VLESS client id: random (version 4), never the placeholder.
    static let uuid: String = {
        var id = UUID().uuidString.lowercased()
        while id == uuidPlaceholder { id = UUID().uuidString.lowercased() }
        return id
    }()

    private static func randomHex(_ count: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        if SecRandomCopyBytes(kSecRandomDefault, count, &bytes) != errSecSuccess {
            bytes = (0 ..< count).map { _ in UInt8.random(in: .min ... .max) }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// For log lines that echo a config.
    static func redact(_ text: String) -> String {
        text.replacingOccurrences(of: password, with: "<bridge-password>").replacingOccurrences(of: uuid, with: "<bridge-uuid>")
    }

    /// sing-box: the pair on every socks outbound aimed at a bridge. An outbound
    /// that already names its own user is left alone. Harmless where the bridge
    /// wants no password: the client offers username/password and the server is
    /// free to answer "no authentication", which sing-box accepts.
    static func applyToSingbox(_ json: String) -> String {
        guard var root = JSON.object(json), var outbounds = root["outbounds"] as? [[String: Any]] else {
            return json // not ours to rewrite; no bridges run for it
        }
        var changed = false
        for i in outbounds.indices where outbounds[i]["server"] as? String == BridgePorts.socksHost {
            switch outbounds[i]["type"] as? String {
            case "socks":
                guard (outbounds[i]["username"] as? String ?? "").isEmpty else { continue }
                outbounds[i]["username"] = username
                outbounds[i]["password"] = password
                changed = true
            case "vless":
                // The outbound to the xray bridge: the UUID in place of the placeholder.
                guard outbounds[i]["uuid"] as? String == uuidPlaceholder else { continue }
                outbounds[i]["uuid"] = uuid
                changed = true
            default:
                continue
            }
        }
        guard changed else { return json }
        root["outbounds"] = outbounds
        return serialize(root) ?? json
    }

    /// xray sidecar: on its VLESS inbounds the UUID as the one client, whatever the
    /// sidecar lists. On SOCKS5 inbounds (a sidecar written before the bridges
    /// carried UDP) password authentication and no UDP, as before: SOCKS5 UDP is
    /// not covered by the password, and sing-box's socks outbounds to it are TCP-only.
    static func applyToXray(_ json: String) -> String {
        guard var root = JSON.object(json), var inbounds = root["inbounds"] as? [[String: Any]] else {
            return json
        }
        for i in inbounds.indices {
            var settings = inbounds[i]["settings"] as? [String: Any] ?? [:]
            switch inbounds[i]["protocol"] as? String {
            case "vless":
                settings["clients"] = [["id": uuid]]
                settings["decryption"] = "none"
                settings["flow"] = nil
            case "socks":
                settings["auth"] = "password"
                settings["accounts"] = [["user": username, "pass": password]]
                settings["udp"] = false
            default:
                continue
            }
            inbounds[i]["settings"] = settings
        }
        root["inbounds"] = inbounds
        // VPN4TV: warnings only, also for sidecars written with "debug" before:
        // its output goes to the extension's stdout, which nothing reads, at
        // the cost of formatting every line in a 50 MB process. Release builds
        // also drop the access log, a line per site (LogPrivacy).
        root["log"] = LogPrivacy.xrayLog()
        return serialize(root) ?? json
    }

    /// outline / wireproxy / olcrtc sidecars: the pair on each endpoint.
    static func applyToEndpoints(_ json: String) -> String {
        guard var root = JSON.object(json), var endpoints = root["endpoints"] as? [[String: Any]] else {
            return json
        }
        for i in endpoints.indices where (endpoints[i]["username"] as? String ?? "").isEmpty {
            endpoints[i]["username"] = username
            endpoints[i]["password"] = password
        }
        root["endpoints"] = endpoints
        return serialize(root) ?? json
    }

    static func serialize(_ object: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}
