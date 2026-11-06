@testable import Library
import Foundation
import XCTest

// Helpers for the ports of the Android unit tests (vpn4tv-native,
// app/src/test). JSON is [String: Any] / [Any] as JSONSerialization gives it,
// the way the app's own code reads it.

/// Parsed JSON object; a failure and [:] when it is not one.
func jsonObject(_ text: String?, file: StaticString = #filePath, line: UInt = #line) -> [String: Any] {
    guard let text, let object = JSON.object(text) else {
        XCTFail("not a JSON object: \(text.map { String($0.prefix(80)) } ?? "nil")", file: file, line: line)
        return [:]
    }
    return object
}

/// Compact, keys sorted: how the tests hand JSON to the code under test.
func jsonText(_ object: Any) -> String {
    guard JSONSerialization.isValidJSONObject(object),
          let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    else { return "" }
    return String(decoding: data, as: UTF8.self)
}

/// Order-insensitive for object keys, as the core reads JSON.
func canonical(_ value: Any?) -> String {
    jsonText([value ?? NSNull()])
}

func same(_ a: Any?, _ b: Any?) -> Bool {
    canonical(a) == canonical(b)
}

extension Dictionary where Key == String, Value == Any {
    /// The objects of the array under key, [] when there is none.
    func objects(_ key: String) -> [[String: Any]] {
        (self[key] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
    }
}

func strings(_ value: Any?) -> [String]? {
    (value as? [Any])?.map { $0 as? String ?? "\($0)" }
}

// MARK: - sing-box configs

func outbound(_ config: [String: Any], _ tag: String, file: StaticString = #filePath, line: UInt = #line) -> [String: Any] {
    let matches = config.objects("outbounds").filter { $0["tag"] as? String == tag }
    guard matches.count == 1 else {
        XCTFail("\(matches.count) outbounds tagged \(tag)", file: file, line: line)
        return [:]
    }
    return matches[0]
}

func dns(_ config: [String: Any]) -> [String: Any] {
    config["dns"] as? [String: Any] ?? [:]
}

func dnsServers(_ config: [String: Any]) -> [[String: Any]] {
    dns(config).objects("servers")
}

func dnsRules(_ config: [String: Any]) -> [[String: Any]] {
    dns(config).objects("rules")
}

func dnsServer(_ config: [String: Any], _ tag: String, file: StaticString = #filePath, line: UInt = #line) -> [String: Any] {
    let matches = dnsServers(config).filter { $0["tag"] as? String == tag }
    guard matches.count == 1 else {
        XCTFail("\(matches.count) DNS servers tagged \(tag)", file: file, line: line)
        return [:]
    }
    return matches[0]
}

func routeRules(_ config: [String: Any]) -> [[String: Any]] {
    (config["route"] as? [String: Any] ?? [:]).objects("rules")
}

func cacheFile(_ config: [String: Any]) -> [String: Any]? {
    (config["experimental"] as? [String: Any])?["cache_file"] as? [String: Any]
}

func actions(_ rules: [[String: Any]]) -> [String] {
    rules.map { $0["action"] as? String ?? "" }
}

/// Android's ConfigGenerator.ntpDirectRule() and udpRejectRule(): Apple's
/// generator writes the same rules inline (ConfigGenerator.buildRoute).
let ntpDirectRule: [String: Any] = ["network": "udp", "port": 123, "action": "route", "outbound": "direct"]
let udpRejectRule: [String: Any] = ["network": "udp", "action": "reject"]

func isNtp(_ rule: [String: Any]) -> Bool {
    same(rule, ntpDirectRule)
}

/// Exactly {network: udp, action: reject}, as Android's RussiaDirect.isUdpReject.
func isUdpReject(_ rule: [String: Any]) -> Bool {
    rule.count == 2 && rule["network"] as? String == "udp" && rule["action"] as? String == "reject"
}

/// UDP rules other than the device's clock sync (ntpDirectRule), which goes direct by design.
func udpRules(_ config: [String: Any]) -> [[String: Any]] {
    routeRules(config).filter { $0["network"] as? String == "udp" && !isNtp($0) }
}

func editingOutbound(_ config: [String: Any], _ tag: String, _ edit: (inout [String: Any]) -> Void) -> [String: Any] {
    var config = config
    var outbounds = config.objects("outbounds")
    for i in outbounds.indices where outbounds[i]["tag"] as? String == tag {
        edit(&outbounds[i])
    }
    config["outbounds"] = outbounds
    return config
}

func editingDnsServer(_ config: [String: Any], _ tag: String, _ edit: (inout [String: Any]) -> Void) -> [String: Any] {
    var config = config
    var section = dns(config)
    var servers = section.objects("servers")
    for i in servers.indices where servers[i]["tag"] as? String == tag {
        edit(&servers[i])
    }
    section["servers"] = servers
    config["dns"] = section
    return config
}

func editingRouteRules(_ config: [String: Any], _ edit: (inout [[String: Any]]) -> Void) -> [String: Any] {
    var config = config
    var route = config["route"] as? [String: Any] ?? [:]
    var rules = route.objects("rules")
    edit(&rules)
    route["rules"] = rules
    config["route"] = route
    return config
}

// MARK: - proxies

/// The proxies of the Android tests. Keys and hosts are made up.
enum TestProxies {
    static func outline(_ tag: String = "OL") -> ProxyConfig {
        ProxyConfig(tag: tag, type: "shadowsocks", server: "192.0.2.10", serverPort: 8388, outbound: [:],
                    outlineUrl: "ss://Y2hhY2hhMjAtaWV0Zi1wb2x5MTMwNTpzZWNyZXQ@192.0.2.10:8388/?outline=1&prefix=%16%03%01#OL")
    }

    static func outlineDynamic(_ tag: String = "OLD") -> ProxyConfig {
        ProxyConfig(tag: tag, type: "shadowsocks", server: "", serverPort: 0, outbound: [:],
                    outlineDynamicUrl: "https://keys.example.net/ssconf/abc")
    }

    static func awg(_ tag: String = "AWG") -> ProxyConfig {
        ProxyConfig(tag: tag, type: "wireguard", server: "192.0.2.20", serverPort: 51820, outbound: [:],
                    awgIni: "[Interface]\nPrivateKey = x\nAddress = 10.8.1.2/32\n\n[Peer]\nPublicKey = y\nEndpoint = 192.0.2.20:51820\n")
    }

    static func olcrtc(_ tag: String = "OLC") -> ProxyConfig {
        ProxyConfig(tag: tag, type: "olcrtc", server: "", serverPort: 0, outbound: [:], olcrtcUrl: "olcrtc://example")
    }

    static func trustTunnel(_ tag: String = "TT") -> ProxyConfig {
        ProxyConfig(tag: tag, type: "trusttunnel", server: "", serverPort: 0, outbound: [:], ttUrl: "tt://?AAEB")
    }

    static func native(_ tag: String = "SS") -> ProxyConfig {
        ProxyConfig(tag: tag, type: "shadowsocks", server: "192.0.2.30", serverPort: 8388,
                    outbound: ["type": "shadowsocks", "tag": tag, "server": "192.0.2.30", "server_port": 8388,
                               "method": "aes-256-gcm", "password": "secret"])
    }

    static func xray(_ tag: String = "XH") -> ProxyConfig {
        ProxyConfig(tag: tag, type: "vless", server: "192.0.2.40", serverPort: 443, outbound: [:],
                    xrayOutbound: ["protocol": "vless"])
    }
}

// MARK: - fixtures

/// Fixtures/ holds copies of Android's app/src/test/resources, byte for byte.
enum Fixtures {
    private static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures", isDirectory: true)

    /// A fixture as it is, nil when there is none.
    static func text(_ path: String) -> String? {
        try? String(contentsOf: directory.appendingPathComponent(path), encoding: .utf8)
    }

    /// A file of Fixtures/config-upgrade (what Android's 5.3.x generator wrote,
    /// bridge port base 30000) as Apple's generator wrote it before the bridges
    /// carried UDP (6d77507^): the bridges on BridgePorts.socksHost from
    /// BridgePorts.base, no bind_interface, no {outbound: any} DNS rule (gone from
    /// Apple's generator since b05f554, sing-box 1.12's domain_resolver), a listen
    /// address on each sidecar endpoint. For the fixtures without TrustTunnel this is
    /// that generator's output exactly; TrustTunnel came to Apple after it.
    static func upgrade(_ name: String) -> String? {
        text("config-upgrade/\(name)").map { JSON.string(appleShape(jsonObject($0))) }
    }

    private static let androidPortBase = 30000

    private static func appleShape(_ value: Any) -> Any {
        if var object = value as? [String: Any] {
            object["bind_interface"] = nil
            for (key, item) in object {
                object[key] = appleShape(item)
            }
            for key in ["server", "listen"] where object[key] as? String == "127.0.0.127" {
                object[key] = BridgePorts.socksHost
            }
            for key in ["server_port", "port"] {
                if let port = object[key] as? Int, (androidPortBase ..< androidPortBase + 5000).contains(port) {
                    object[key] = port - androidPortBase + BridgePorts.base
                }
            }
            if let endpoints = object["endpoints"] as? [[String: Any]] {
                object["endpoints"] = endpoints.map { endpoint -> [String: Any] in
                    var endpoint = endpoint
                    if endpoint["listen"] == nil { endpoint["listen"] = BridgePorts.socksHost }
                    return endpoint
                }
            }
            return object
        }
        if let array = value as? [Any] {
            let anyRule: [String: Any] = ["outbound": "any", "server": "dns-direct"]
            return array.filter { !same($0, anyRule) }.map(appleShape)
        }
        return value
    }
}
