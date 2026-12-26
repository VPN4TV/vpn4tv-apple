@testable import Library
import Foundation
import XCTest

/// Port of RealityKeyFilterTest.kt.
final class RealityKeyFilterTests: XCTestCase {
    // 32 bytes in URL-safe base64 without padding: 43 characters.
    private let key = "Xj9-3kQw7Z_aB1cD2eF3gH4iJ5kL6mN7oP8qR9sT0uV"

    private func server(_ tag: String, _ pbk: String, sid: String = "0123abcd") -> ProxyConfig {
        ProxyConfig(tag: tag, type: "vless", server: "192.0.2.10", serverPort: 443, outbound: [
            "type": "vless", "tag": tag,
            "tls": ["enabled": true, "reality": ["enabled": true, "public_key": pbk, "short_id": sid]],
        ])
    }

    private func link(_ tag: String, _ pbk: String, sid: String = "0123abcd", type: String = "tcp") -> String {
        "vless://11111111-2222-3333-4444-555555555555@192.0.2.10:443?security=reality&sni=example.com&fp=chrome&pbk=\(pbk)&sid=\(sid)&type=\(type)#\(tag)"
    }

    func testAKeyOf32BytesWithAHexShortIdIsTaken() {
        XCTAssertEqual(key.count, 43)
        XCTAssertTrue(ProxyParser.usableRealityKey(key, "0123abcd"))
        XCTAssertTrue(ProxyParser.usableRealityKey(key, ""))
        XCTAssertTrue(ProxyParser.usableRealityKey(key, "0123456789ABCDEF"))
    }

    func testWhatTheCoreRefusesIsNotTaken() {
        XCTAssertFalse(ProxyParser.usableRealityKey("", ""), "empty: the entry of report 3UAWQN")
        XCTAssertFalse(ProxyParser.usableRealityKey(String(key.dropLast()), ""), "too short")
        XCTAssertFalse(ProxyParser.usableRealityKey(key + "A", ""), "too long")
        XCTAssertFalse(ProxyParser.usableRealityKey(key.dropLast() + "=", ""), "padded")
        XCTAssertFalse(ProxyParser.usableRealityKey(key.replacingOccurrences(of: "-", with: "+"), ""), "standard alphabet")
        XCTAssertFalse(ProxyParser.usableRealityKey(key, "abc"), "odd short id")
        XCTAssertFalse(ProxyParser.usableRealityKey(key, "zz"), "not hex")
        XCTAssertFalse(ProxyParser.usableRealityKey(key, "0123456789abcdef01"), "nine bytes: the core has room for eight")
        XCTAssertFalse(ProxyParser.usableRealityKey(key + "\n", ""), "a line end after the key")
    }

    func testAServerWithAWrongKeyIsNotKeptOneWithARightKeyIs() {
        XCTAssertTrue(ProxyParser.usableReality(server("Server", key)))
        XCTAssertFalse(ProxyParser.usableReality(server("Empty", "")))
        XCTAssertFalse(ProxyParser.usableReality(server("Short", "short")))
        XCTAssertFalse(ProxyParser.usableReality(server("LongId", key, sid: "0123456789abcdef01")))
    }

    func testAServerWithoutRealityIsNotLookedAt() {
        var plain = ProxyConfig(tag: "P", type: "vless", server: "192.0.2.1", serverPort: 443, outbound: ["type": "vless", "tag": "P"])
        XCTAssertTrue(ProxyParser.usableReality(plain))
        plain.outbound["tls"] = ["enabled": true, "reality": ["enabled": false, "public_key": ""]]
        XCTAssertTrue(ProxyParser.usableReality(plain), "REALITY written and turned off")
        plain.xrayOutbound = ["streamSettings": ["security": "reality", "realitySettings": ["publicKey": "", "shortId": ""]]]
        XCTAssertFalse(ProxyParser.usableReality(plain), "the Xray bridge's own REALITY")
        plain.xrayOutbound = ["streamSettings": ["security": "reality", "realitySettings": ["publicKey": key, "shortId": "ab12"]]]
        XCTAssertTrue(ProxyParser.usableReality(plain))
    }

    func testOneWrongEntryLeavesTheRestOfASubscription() {
        // Report 3UAWQN: six servers, one of them a placeholder with an empty key.
        let lines = [link("Server", key), link("Placeholder", ""), link("Third", key), link("LongId", key, sid: "0123456789abcdef01")]
        XCTAssertEqual(ProxyParser.parseSubscription(lines.joined(separator: "\n")).map(\.tag), ["Server", "Third"])
        XCTAssertNil(ProxyParser.parse(link("Placeholder", "")))
        XCTAssertEqual(ProxyParser.parse(link("Server", key))?.tag, "Server")
    }

    func testAServerOnTheXrayBridgeIsFilteredTheSameWay() {
        // xhttp is not a transport of the core: such a server goes through the Xray bridge.
        let lines = [link("Bridged", key, type: "xhttp"), link("BridgedEmpty", "", type: "xhttp")]
        let parsed = ProxyParser.parseSubscription(lines.joined(separator: "\n"))
        XCTAssertEqual(parsed.map(\.tag), ["Bridged"])
        XCTAssertNotNil(parsed.first?.xrayOutbound)
    }
}
