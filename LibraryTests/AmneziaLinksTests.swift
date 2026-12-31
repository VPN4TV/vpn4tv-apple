@testable import Library
import Compression
import Foundation
import XCTest

/// Port of AmneziaLinksTest.kt. The samples of the server's side, with keys made for them
/// (Fixtures/awg-links/links.json): a link and the .conf the bridge has to get, "" for a link that is left out.
final class AmneziaLinksTests: XCTestCase {
    private struct Sample: Decodable {
        let name: String
        let uri: String
        let conf: String
    }

    private func samples() throws -> [Sample] {
        try JSONDecoder().decode([Sample].self, from: Data(XCTUnwrap(Fixtures.text("awg-links/links.json")).utf8))
    }

    private func other(_ name: String) -> String { "tt://?AAEBAQtiZWxsLmE0ZS5hcg#\(name)" }

    private func inis(_ body: String) -> [String] { ProxyParser.parseSubscription(body).map { $0.awgIni ?? $0.tag } }

    func testEverySampleAloneAndAmongOtherLines() throws {
        let samples = try samples()
        XCTAssertGreaterThanOrEqual(samples.count, 19)
        for sample in samples {
            let expected = sample.conf.isEmpty ? [] : [sample.conf]
            XCTAssertEqual(inis(sample.uri), expected, sample.name)
            XCTAssertEqual(inis("\(other("One"))\n\(sample.uri)\n\(other("Two"))\n"), ["One"] + expected + ["Two"], sample.name)
            // A vpn:// line in front used to take the whole subscription.
            XCTAssertEqual(inis("\(sample.uri)\n\(other("One"))"), expected + ["One"], sample.name)
        }
    }

    func testTheServerIsReadFromTheConfig() throws {
        let byName = try Dictionary(uniqueKeysWithValues: samples().map { ($0.name, $0.uri) })
        let hostname = try XCTUnwrap(ProxyParser.parseSubscription(XCTUnwrap(byName["awg31-hostname"])).first)
        XCTAssertEqual(hostname.type, "wireguard")
        XCTAssertEqual(hostname.server, "localhost")
        XCTAssertEqual(try ProxyParser.parseSubscription(XCTUnwrap(byName["awg20-h-ranges"])).first?.tag, "NL AWG 2.0")
    }

    private func amneziaVPN(_ root: [String: Any], length: UInt32? = nil) throws -> String {
        let json = try JSONSerialization.data(withJSONObject: root)
        let packed = try (json as NSData).compressed(using: .zlib) as Data
        var bytes = withUnsafeBytes(of: (length ?? UInt32(json.count)).bigEndian) { Data($0) }
        // Foundation writes raw DEFLATE; AmneziaVPN's has the zlib header and a checksum nobody reads.
        bytes.append(contentsOf: [0x78, 0x9C])
        bytes.append(packed)
        bytes.append(contentsOf: [0, 0, 0, 0])
        return "vpn://" + bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private func container(_ name: String, _ proto: String, _ lastConfig: [String: Any]) throws -> [String: Any] {
        let text = try String(decoding: JSONSerialization.data(withJSONObject: lastConfig), as: UTF8.self)
        return ["container": name, proto: ["last_config": text]]
    }

    private let conf = """
    [Interface]
    PrivateKey = yAnz5TF+lXXJte14tji3zlMNq+hd2rYUIgJBgB3fBmk=
    DNS = $PRIMARY_DNS, 9.9.9.9

    [Peer]
    PublicKey = xTIBA5rboUvnH4htodjb6e697QjLERt1NAB4mZqp8Dg=
    Endpoint = 203.0.113.50:55424

    """

    func testTheDefaultContainerComesFirstAndTheLengthIsAHint() throws {
        let root: [String: Any] = try [
            "containers": [
                container("amnezia-awg", "awg", ["config": conf.replacingOccurrences(of: "203.0.113.50", with: "203.0.113.99")]),
                container("amnezia-wireguard", "wireguard", ["config": conf, "mtu": 1280]),
            ],
            "defaultContainer": "amnezia-wireguard",
            "description": "Home\nEndpoint = 1.2.3.4:5",
            "dns1": "1.1.1.1",
        ]
        let parsed = try XCTUnwrap(ProxyParser.parseSubscription(amneziaVPN(root, length: 255)).first)
        XCTAssertEqual(parsed.server, "203.0.113.50")
        XCTAssertEqual(parsed.awgIni, "# Home Endpoint = 1.2.3.4:5\n"
            + conf.replacingOccurrences(of: "[Interface]\n", with: "[Interface]\nMTU = 1280\n")
            .replacingOccurrences(of: "$PRIMARY_DNS", with: "1.1.1.1"))
    }

    func testALongConfigIsUnpackedWholeAndItsOwnMTUStays() throws {
        let long = conf.replacingOccurrences(of: "[Interface]\n", with: "[Interface]\r\nmtu = 1200\n")
            .replacingOccurrences(of: "$PRIMARY_DNS", with: "1.1.1.1") + "# " + String(repeating: "x", count: 40000) + "\n"
        let root: [String: Any] = try ["containers": [container("a", "awg", ["config": long, "mtu": "1376"])], "hostName": "h"]
        XCTAssertEqual(try inis(amneziaVPN(root, length: 255)), ["# h\n" + long])
    }

    func testALinkThatHoldsNothingForUsIsLeftOut() throws {
        XCTAssertEqual(try inis(amneziaVPN(["containers": [Any]()])), [])
        XCTAssertEqual(inis("vpn://AAAA"), [])
        XCTAssertEqual(inis("vpn://" + Data("only text".utf8).base64EncodedString()), [])
    }
}
