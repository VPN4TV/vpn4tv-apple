@testable import Library
import Foundation
import XCTest

/// Port of ServerNamesTest.kt.
final class ServerNamesTests: XCTestCase {
    // A seller's mark behind «.ru», as in report L6MX28.
    private let mark = "\u{200d}\u{200b}\u{200c}\u{200c}\u{200b}\u{2060}\u{feff}\u{200d}"
    private let uuid = "6b0c1f0e-2f0e-4b53-9a0b-5d5b0c6f3a11"

    private func encoded(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: .alphanumerics)! }

    func testCharactersNobodySeesAreNoPartOfAName() {
        XCTAssertEqual(ServerNames.ascii("cdn.example.ru" + mark), "cdn.example.ru")
        XCTAssertEqual(ServerNames.ascii(mark + "cdn.\u{200b}example.ru\u{00ad} "), "cdn.example.ru")
        XCTAssertEqual(ServerNames.ascii("192.0.2.1" + mark), "192.0.2.1")
    }

    func testANationalNameGoesInItsXnForm() {
        XCTAssertEqual(ServerNames.ascii("пример.рф"), "xn--e1afmkfd.xn--p1ai")
        XCTAssertEqual(ServerNames.ascii("cdn.ПРИМЕР.рф" + mark), "cdn.xn--e1afmkfd.xn--p1ai")
        // The examples of RFC 3492, section 7.1, and names in use.
        XCTAssertEqual(ServerNames.ascii("bücher.example"), "xn--bcher-kva.example")
        XCTAssertEqual(ServerNames.ascii("例え.テスト"), "xn--r8jz45g.xn--zckzah")
        XCTAssertEqual(ServerNames.ascii("почемужеонинеговорятпорусски"), "xn--b1abfaaepdrnnbgefbadotcwatmq2g4l")
        XCTAssertEqual(ServerNames.ascii("Hello-Another-Way-それぞれの場所"), "xn--hello-another-way--fc4qua05auwb3674vfr0b")
    }

    func testAPlainNameComesBackAsItIs() {
        for name in ["", "example.com", "Example.COM", "192.0.2.1", "2001:db8::1", "[2001:db8::1]", "a.example,b.example", "*.example.com"] {
            XCTAssertEqual(ServerNames.ascii(name), name)
        }
    }

    func testEveryNameOfAServerFromALinkIsCleanedAndItsTitleIsNot() throws {
        let title = "👨‍👩‍👧 Дом"
        let link = "vless://\(uuid)@ws.example.ru\(encoded(mark)):443?type=ws&security=tls&path=%2Fx&sni=\(encoded("sni.example.ru" + mark))&host=\(encoded("хост.рф"))#\(encoded(title))"
        let proxy = try XCTUnwrap(ProxyParser.parse(link))
        XCTAssertEqual(proxy.tag, title)
        XCTAssertEqual(proxy.server, "ws.example.ru")
        XCTAssertEqual(proxy.outbound["server"] as? String, "ws.example.ru")
        XCTAssertEqual((proxy.outbound["tls"] as? [String: Any])?["server_name"] as? String, "sni.example.ru")
        var settings = proxy.outbound
        settings["tag"] = ""
        let text = try String(data: JSONSerialization.data(withJSONObject: settings), encoding: .utf8)!
        XCTAssertTrue(text.contains(ServerNames.ascii("хост.рф")), text)
        XCTAssertNil(text.unicodeScalars.first { !$0.isASCII }, text)
    }

    func testSoIsEveryNameOfAnXhttpServer() throws {
        let link = "vless://\(uuid)@xh.example.ru\(encoded(mark)):443?type=xhttp&security=tls&path=%2Fx&sni=\(encoded("sni.example.ru" + mark))&host=\(encoded("host.example.ru" + mark))#X"
        let xray = try XCTUnwrap(ProxyParser.parse(link)?.xrayOutbound)
        let text = try String(data: JSONSerialization.data(withJSONObject: xray), encoding: .utf8)!
        for name in ["xh.example.ru", "sni.example.ru", "host.example.ru"] { XCTAssertTrue(text.contains("\"\(name)\""), "\(name) in \(text)") }
        XCTAssertNil(text.unicodeScalars.first { !$0.isASCII }, text)
    }

    func testTheBridgesThatReadTextGetTheCleanNameToo() {
        let awg = ProxyConfig(tag: "W", type: "wireguard", server: "wg.example.ru" + mark, serverPort: 51820, outbound: [:],
                              awgIni: "[Peer]\nEndpoint = wg.example.ru\(mark):51820\n")
        XCTAssertEqual(ServerNames.plain(awg).awgIni, "[Peer]\nEndpoint = wg.example.ru:51820\n")
    }

    func testAReadyConfigOfTheCoreIsLeftAlone() throws {
        // «server» in a DNS rule is the tag of a DNS server there, and a tag may be in any language.
        let config = #"{"inbounds":[{"type":"tun"}],"outbounds":[],"dns":{"rules":[{"server":"днс"}]}}"#
        let proxy = try XCTUnwrap(ProxyParser.parseSubscription(config).first)
        XCTAssertEqual(proxy.tag, ProxyConfig.singboxPassthroughTag)
        let rules = (proxy.outbound["dns"] as? [String: Any])?["rules"] as? [[String: Any]]
        XCTAssertEqual(rules?.first?["server"] as? String, "днс")
    }
}
