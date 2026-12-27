@testable import Library
import Foundation
import Libbox
import XCTest

/// VPN4TV: OutboundSkip against the core this build carries: its own words for
/// a server it cannot set up, and that the config passes once that server is
/// left out. The loop is the one ExtensionProvider.startService runs.
final class OutboundSkipCoreTests: XCTestCase {
    private let key = "Xj9-3kQw7Z_aB1cD2eF3gH4iJ5kL6mN7oP8qR9sT0uV"

    private func shadowsocks(_ tag: String, method: String) -> [String: Any] {
        ["type": "shadowsocks", "tag": tag, "server": "192.0.2.1", "server_port": 8388, "method": method, "password": "password"]
    }

    private func vless(_ tag: String, publicKey: String) -> [String: Any] {
        [
            "type": "vless", "tag": tag, "server": "192.0.2.2", "server_port": 443, "uuid": "11111111-2222-3333-4444-555555555555",
            "tls": [
                "enabled": true, "server_name": "example.com",
                "utls": ["enabled": true, "fingerprint": "chrome"],
                "reality": ["enabled": true, "public_key": publicKey, "short_id": "ab12"],
            ],
        ]
    }

    private func config(_ servers: [[String: Any]]) -> String {
        let tags = servers.map { $0.str("tag") }
        let outbounds: [[String: Any]] = [
            ["type": "urltest", "tag": "auto", "outbounds": tags],
            ["type": "selector", "tag": "select", "outbounds": ["auto"] + tags],
        ] + servers + [["type": "direct", "tag": "direct"]]
        return BridgeAuth.serialize(["log": ["disabled": true], "outbounds": outbounds, "route": ["final": "select"]])!
    }

    private func check(_ content: String) -> String? {
        var error: NSError?
        LibboxCheckConfig(content, &error)
        return error?.localizedDescription
    }

    func testTheCoreTakesTheConfigOnceTheServersItRefusesAreLeftOut() throws {
        var attempt = config([
            shadowsocks("Good", method: "aes-128-gcm"),
            shadowsocks("BadMethod", method: "bogus-method"),
            vless("GoodReality", publicKey: key),
            vless("BadKey", publicKey: "short"),
        ])
        var leftOut: [String] = []
        var reasons: [String] = []
        while let words = check(attempt) {
            let index = try XCTUnwrap(OutboundSkip.failedIndex(words), "the core's words: \(words)")
            let next = try XCTUnwrap(OutboundSkip.without(attempt, index: index), "nothing to leave out for: \(words)")
            leftOut.append(next.tag)
            reasons.append(OutboundSkip.reason(words))
            attempt = next.config
            XCTAssertLessThanOrEqual(leftOut.count, OutboundSkip.max)
        }
        XCTAssertEqual(leftOut, ["BadMethod", "BadKey"], "reasons: \(reasons)")
        let left = JSON.object(attempt)?.objArr("outbounds")?.map { $0.str("tag") }
        XCTAssertEqual(left, ["auto", "select", "Good", "GoodReality", "direct"])
    }

    func testTheKeysTheParserKeepsAreOnesTheCoreTakes() {
        // The parser's check and the core's agree at the edges: what usableRealityKey passes, the core sets up.
        for (publicKey, shortId) in [(key, ""), (key, "0123456789abcdef"), (key, "AB12")] {
            XCTAssertTrue(ProxyParser.usableRealityKey(publicKey, shortId))
            var server = vless("S", publicKey: publicKey)
            var tls = server.obj("tls")!
            tls["reality"] = ["enabled": true, "public_key": publicKey, "short_id": shortId]
            server["tls"] = tls
            XCTAssertNil(check(config([server])), "short id «\(shortId)»")
        }
    }

    func testServersTheCoreRefusesWhileReadingTheConfigAreLeftOutToo() throws {
        // Another stage and other words of the core: «decode config: outbounds[N]…».
        let xhttp = ["type": "trojan", "tag": "TrojanXhttp", "server": "192.0.2.3", "server_port": 443, "password": "x",
                     "tls": ["enabled": true], "transport": ["type": "xhttp", "path": "/x"]] as [String: Any]
        var port = shadowsocks("Port", method: "aes-128-gcm")
        port["server_port"] = 70000
        let obfs = ["type": "hysteria2", "tag": "Obfs", "server": "192.0.2.4", "server_port": 443, "password": "x",
                    "tls": ["enabled": true], "obfs": ["type": "none", "password": ""]] as [String: Any]
        var attempt = config([xhttp, shadowsocks("Good", method: "aes-128-gcm"), port, obfs])
        var leftOut: [String] = []
        while let words = check(attempt) {
            let index = try XCTUnwrap(OutboundSkip.failedIndex(words), "the core's words: \(words)")
            let next = try XCTUnwrap(OutboundSkip.without(attempt, index: index), "nothing to leave out for: \(words)")
            leftOut.append(next.tag)
            attempt = next.config
            XCTAssertLessThanOrEqual(leftOut.count, OutboundSkip.max)
        }
        XCTAssertEqual(leftOut, ["TrojanXhttp", "Port", "Obfs"])
    }

    func testAKeyWithOneServerTheCoreRefusesIsGeneratedWithoutIt() throws {
        // The generator's whole config (tun, DNS, routes) through the core's check, as when a key is added.
        let lines = [
            "ss://\(Data("aes-128-gcm:password".utf8).base64EncodedString())@192.0.2.1:8388#Good",
            "ss://\(Data("bogus-method:password".utf8).base64EncodedString())@192.0.2.3:8388#BadMethod",
            "vless://11111111-2222-3333-4444-555555555555@192.0.2.2:443?security=reality&sni=example.com&fp=chrome&pbk=\(key)&sid=ab12&type=tcp#GoodReality",
        ]
        let parsed = ProxyParser.parseSubscription(lines.joined(separator: "\n"))
        XCTAssertEqual(parsed.map(\.tag), ["Good", "BadMethod", "GoodReality"], "the parser cannot tell a method the core does not know")
        XCTAssertNotNil(check(try ConfigGenerator.generateFull(parsed).singbox), "the whole key is refused as it is")
        let made = try OutboundSkip.generate(parsed)
        XCTAssertEqual(made.proxies.map(\.tag), ["Good", "GoodReality"])
        XCTAssertEqual(made.leftOut.map(\.tag), ["BadMethod"])
        XCTAssertNil(check(made.config.singbox))
    }
}
