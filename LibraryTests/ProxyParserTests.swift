@testable import Library
import Foundation
import XCTest

/// Port of ProxyParserTest.kt.
final class ProxyParserTests: XCTestCase {
    // A real-length TLV payload (the dead bell test key from the desktop tests).
    private let payload =
        "AAEBAQtiZWxsLmE0ZS5hcgULdnBuNHR2LXRlc3QGGGNkNzY1OWFmM2QzM2I3NDllMjIwYTcyOAIQYmVsbC5hNGUuYXI6ODQ0MwwOVlBONFRWIFRUIHRlc3Q"

    private var fingerprintTag: String {
        "TrustTunnel \(payload.suffix(6))"
    }

    func testTrustTunnelLabelBecomesTheTagAndLeavesTheLink() throws {
        let proxy = try XCTUnwrap(ProxyParser.parse("tt://?\(payload)#US10T%20%C2%B7%20960663"))
        XCTAssertEqual(proxy.tag, "US10T · 960663")
        XCTAssertEqual(proxy.ttUrl, "tt://?\(payload)")
    }

    func testTrustTunnelWithoutLabelKeepsTheFingerprint() throws {
        let proxy = try XCTUnwrap(ProxyParser.parse("tt://?\(payload)"))
        XCTAssertEqual(proxy.tag, fingerprintTag)
        XCTAssertEqual(proxy.ttUrl, "tt://?\(payload)")
    }

    func testTrustTunnelEmptyLabelFallsBackToTheFingerprint() throws {
        let proxy = try XCTUnwrap(ProxyParser.parse("tt://?\(payload)#"))
        XCTAssertEqual(proxy.tag, fingerprintTag)
        XCTAssertEqual(proxy.ttUrl, "tt://?\(payload)")
    }

    func testTrustTunnelBrokenLabelFallsBackToTheFingerprint() throws {
        let proxy = try XCTUnwrap(ProxyParser.parse("tt://?\(payload)#US10T%ZZ"))
        XCTAssertEqual(proxy.tag, fingerprintTag)
    }

    func testTrustTunnelQuestionMarkIsOptional() throws {
        let proxy = try XCTUnwrap(ProxyParser.parse("tt://\(payload)#DE11T"))
        XCTAssertEqual(proxy.tag, "DE11T")
        XCTAssertEqual(proxy.ttUrl, "tt://?\(payload)")
    }

    func testTrustTunnelPayloadMustBeBase64Url() {
        XCTAssertNil(ProxyParser.parse("tt://?Ab Cd\(payload)#US10T"))
        XCTAssertNil(ProxyParser.parse("tt://?#US10T"))
    }

    // hysteria2: the host and port part. Android reads it with a Uri-free
    // helper (android.net.Uri is a stub on the JVM); Apple has none, so these
    // go through ProxyParser.parse and read what the outbound dials.

    // The shape the backend issues for hy2-only nodes (vpn-service.js, regen-keys.js).
    private let backendHy2 =
        "hysteria2://0192f0c4-7d3a-7b1e-9c2a-5f4e3d2c1b0a@hy.example.net:8443,9443,20000-40000/?sni=example.net&insecure=0#HY123_7"

    /// Android's Hysteria2Endpoint: the host, the port (the first hop port for a
    /// port list) and the hop list in sing-box form.
    private struct Endpoint: Equatable {
        let host: String
        let port: Int
        var serverPorts: [String]? = nil
    }

    private func endpoint(_ uri: String) -> Endpoint? {
        guard let proxy = ProxyParser.parse(uri) else { return nil }
        let outbound = proxy.outbound
        return Endpoint(host: outbound["server"] as? String ?? "", port: outbound["server_port"] as? Int ?? proxy.serverPort,
                        serverPorts: outbound["server_ports"] as? [String])
    }

    /// The port fields of the outbound (Android's putHysteria2Ports).
    private func portFields(_ uri: String) -> [String: Any] {
        ProxyParser.parse(uri)?.outbound ?? [:]
    }

    func testHysteria2BackendPortListHopsOverEveryEntry() throws {
        let hy2 = try XCTUnwrap(endpoint(backendHy2))
        XCTAssertEqual(hy2, Endpoint(host: "hy.example.net", port: 8443, serverPorts: ["8443:8443", "9443:9443", "20000:40000"]))
        let outbound = portFields(backendHy2)
        XCTAssertNil(outbound["server_port"])
        XCTAssertEqual(strings(outbound["server_ports"]), ["8443:8443", "9443:9443", "20000:40000"])
        XCTAssertEqual(outbound["hop_interval"] as? String, "30s")
    }

    func testHysteria2SinglePortStaysServerPort() throws {
        // hy2-keygen.js
        let link = "hysteria2://pass@hy.example.net:443/?sni=example.net&insecure=0#HY123_7"
        XCTAssertEqual(endpoint(link), Endpoint(host: "hy.example.net", port: 443))
        let outbound = portFields(link)
        XCTAssertEqual(outbound["server_port"] as? Int, 443)
        XCTAssertNil(outbound["server_ports"])
        XCTAssertNil(outbound["hop_interval"])

        XCTAssertEqual(endpoint("hy2://pass@1.2.3.4:8443?sni=x#name"), Endpoint(host: "1.2.3.4", port: 8443))
        XCTAssertEqual(endpoint("hysteria2://pass@1.2.3.4:1"), Endpoint(host: "1.2.3.4", port: 1))
        XCTAssertEqual(endpoint("hysteria2://pass@1.2.3.4:65535#name"), Endpoint(host: "1.2.3.4", port: 65535))
        XCTAssertEqual(portFields("hysteria2://pass@1.2.3.4:8443")["server_port"] as? Int, 8443)
    }

    func testHysteria2WithoutPortDialsDefault443() {
        for link in [
            "hysteria2://pass@example.com",
            "hysteria2://pass@example.com/?sni=x",
            "hysteria2://pass@example.com?sni=x",
            "hysteria2://pass@example.com#name",
            "hysteria2://pass@example.com:/?sni=x",
        ] {
            XCTAssertEqual(endpoint(link), Endpoint(host: "example.com", port: 443), link)
        }
    }

    func testHysteria2AnyRangeOrSeveralPortsHopInLinkOrder() {
        XCTAssertEqual(endpoint("hysteria2://pass@h.example:20000-40000/?sni=x")?.serverPorts, ["20000:40000"])
        XCTAssertEqual(endpoint("hysteria2://pass@h.example:8443-8443")?.serverPorts, ["8443:8443"])
        XCTAssertEqual(endpoint("hysteria2://pass@h.example:9443,8443")?.serverPorts, ["9443:9443", "8443:8443"])
        XCTAssertEqual(endpoint("hysteria2://pass@h.example:1-65535#name")?.serverPorts, ["1:65535"])
        XCTAssertEqual(endpoint("hysteria2://pass@h.example:40000-50000,443")?.serverPorts, ["40000:50000", "443:443"])
    }

    func testHysteria2Ipv6HostLosesBracketsAndKeepsItsPorts() {
        XCTAssertEqual(
            endpoint("hysteria2://pass@[2001:db8::1]:8443,9443/?sni=example.net"),
            Endpoint(host: "2001:db8::1", port: 8443, serverPorts: ["8443:8443", "9443:9443"])
        )
        XCTAssertEqual(endpoint("hysteria2://pass@[2001:db8::1]:8443#name"), Endpoint(host: "2001:db8::1", port: 8443))
        XCTAssertEqual(endpoint("hysteria2://pass@[2001:db8::1]/?sni=x"), Endpoint(host: "2001:db8::1", port: 443))
        XCTAssertEqual(endpoint("hysteria2://pass@[2001:db8::1]"), Endpoint(host: "2001:db8::1", port: 443))
    }

    func testHysteria2BrokenPortListFallsBackTo443() {
        for ports in [
            "8443,,9443", ",8443", "8443,", "84a3", "8443;9443", "8443, 9443", "+443", "-443",
            "30000-20000", "0", "65536", "1-65536", "0-100", "8443-", "-8443", "20000--40000",
            "99999999999",
        ] {
            XCTAssertEqual(endpoint("hysteria2://pass@hy.example.net:\(ports)/?sni=x"), Endpoint(host: "hy.example.net", port: 443), ports)
        }
        XCTAssertEqual(endpoint("hysteria2://pass@[2001:db8::1]:8443,,9443"), Endpoint(host: "2001:db8::1", port: 443))
    }

    func testHysteria2PasswordQueryAndFragmentStayOutOfTheHost() {
        XCTAssertEqual(endpoint("hysteria2://p@ss:w0rd@hy.example.net:443/"), Endpoint(host: "hy.example.net", port: 443))
        XCTAssertEqual(
            endpoint("hysteria2://pass@hy.example.net:8443,9443#a/b?c@d:1"),
            Endpoint(host: "hy.example.net", port: 8443, serverPorts: ["8443:8443", "9443:9443"])
        )
    }

    func testHysteria2WithoutHostIsRejected() {
        XCTAssertNil(endpoint("hysteria2://pass@:443"))
        XCTAssertNil(endpoint("hysteria2://pass@/?sni=x"))
        XCTAssertNil(endpoint("hysteria2://pass@[2001:db8::1:443"))
    }

    func testHysteria2UnbracketedIpv6WithLetterGroupStaysWhole() {
        XCTAssertEqual(endpoint("hysteria2://p@2001:db8::abcd"), Endpoint(host: "2001:db8::abcd", port: 443))
        XCTAssertEqual(endpoint("hysteria2://p@host:/?sni=x"), Endpoint(host: "host", port: 443))
        XCTAssertEqual(endpoint("hysteria2://p@::ffff:1.2.3.4/?sni=x"), Endpoint(host: "::ffff:1.2.3.4", port: 443))
    }

    func testOneUnparsableLineDoesNotDropTheSubscription() {
        // On the JVM android.net.Uri is a stub, so there the vless line throws
        // inside parse(); here it parses, and a vless line without a host
        // stands in for the one that does not.
        XCTAssertEqual(ProxyParser.parseSubscription("vless://uuid@host:443?security=reality&pbk=Xj9-3kQw7Z_aB1cD2eF3gH4iJ5kL6mN7oP8qR9sT0uV#A\ntt://?\(payload)#DE11T").map(\.tag), ["A", "DE11T"])
        XCTAssertEqual(ProxyParser.parseSubscription("vless://uuid@?security=reality#A\ntt://?\(payload)#DE11T").map(\.tag), ["DE11T"])
    }

    func testXraysUdp443VisionIsPlainVisionForTheCore() {
        // Support chat 2026-11-17: another service's key failed with «unsupported flow: xtls-rprx-vision-udp443».
        XCTAssertEqual(ProxyParser.coreFlow("xtls-rprx-vision-udp443"), "xtls-rprx-vision")
        XCTAssertEqual(ProxyParser.coreFlow("xtls-rprx-vision"), "xtls-rprx-vision")
        XCTAssertEqual(ProxyParser.coreFlow(""), "")
        let proxy = ProxyParser.parse("vless://11111111-2222-3333-4444-555555555555@example.com:443?security=reality&sni=www.apple.com&fp=chrome&pbk=Xj9-3kQw7Z_aB1cD2eF3gH4iJ5kL6mN7oP8qR9sT0uV&sid=ab12&flow=xtls-rprx-vision-udp443&type=tcp#Z")
        XCTAssertEqual(proxy?.outbound["flow"] as? String, "xtls-rprx-vision")
    }

    /// UDP inside the connection of a naive server, where its link says so (uot=2); without a word TCP only.
    func testNaiveCarriesUdpWhereItsLinkSaysSo() throws {
        func outbound(_ query: String) throws -> [String: Any] {
            try XCTUnwrap(ProxyParser.parseSubscription("naive+https://user:pass@nl.example.net:443\(query)#NL1N").first).outbound
        }
        let uot = try XCTUnwrap(outbound("?sni=a.example&uot=2")["udp_over_tcp"] as? [String: Any])
        XCTAssertEqual(uot["enabled"] as? Bool, true)
        XCTAssertEqual(uot["version"] as? Int, 2)
        XCTAssertTrue(ConfigGenerator.carriesUdp(try outbound("?uot=2")))
        for query in ["", "?sni=a.example", "?uot=0", "?uot=3", "?uot=yes"] {
            XCTAssertNil(try outbound(query)["udp_over_tcp"], query)
            XCTAssertFalse(ConfigGenerator.carriesUdp(try outbound(query)), query)
        }
    }
}
