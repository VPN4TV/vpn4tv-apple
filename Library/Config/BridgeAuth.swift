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
/// pair has to as well. The xray inbound also loses UDP: SOCKS5 UDP carries no
/// credentials, and sing-box reaches every bridge over TCP only.
enum BridgeAuth {
    static let username = randomHex(8)
    static let password = randomHex(24)

    private static func randomHex(_ count: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        if SecRandomCopyBytes(kSecRandomDefault, count, &bytes) != errSecSuccess {
            bytes = (0 ..< count).map { _ in UInt8.random(in: .min ... .max) }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// For log lines that echo a config.
    static func redact(_ text: String) -> String {
        text.replacingOccurrences(of: password, with: "<bridge-password>")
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
        for i in outbounds.indices {
            guard outbounds[i]["type"] as? String == "socks",
                  outbounds[i]["server"] as? String == BridgePorts.socksHost,
                  (outbounds[i]["username"] as? String ?? "").isEmpty
            else { continue }
            outbounds[i]["username"] = username
            outbounds[i]["password"] = password
            changed = true
        }
        guard changed else { return json }
        root["outbounds"] = outbounds
        return serialize(root) ?? json
    }

    /// xray sidecar: password authentication and no UDP on its socks inbounds.
    static func applyToXray(_ json: String) -> String {
        guard var root = JSON.object(json), var inbounds = root["inbounds"] as? [[String: Any]] else {
            return json
        }
        for i in inbounds.indices where inbounds[i]["protocol"] as? String == "socks" {
            var settings = inbounds[i]["settings"] as? [String: Any] ?? [:]
            settings["auth"] = "password"
            settings["accounts"] = [["user": username, "pass": password]]
            // SOCKS5 UDP is not covered by the password, and nothing uses it:
            // sing-box's outbounds to the bridge are TCP-only.
            settings["udp"] = false
            inbounds[i]["settings"] = settings
        }
        root["inbounds"] = inbounds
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

    private static func serialize(_ object: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}
