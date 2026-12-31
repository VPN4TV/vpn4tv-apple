@testable import Library
import Foundation
import XCTest

/// The device's time requests past the tunnel (ConfigTransforms.timePastTunnel).
/// Port of DeviceTimeTest.kt; hosts below are made up.
final class DeviceTimeTests: XCTestCase {
    private let sniff: [String: Any] = ["action": "sniff"]
    private let hijack: [String: Any] = ["protocol": "dns", "action": "hijack-dns"]
    private let resolve: [String: Any] = ["network": "udp", "action": "resolve", "server": "dns-remote"]
    private let time: [String: Any] = ["network": "udp", "port": 123, "action": "route", "outbound": "direct"]
    private let refusal: [String: Any] = ["network": "udp", "action": "reject"]
    private let noHints: [String: Any] = ["query_type": ["HTTPS", "SVCB"], "action": "reject"]
    private let fake: [String: Any] = ["query_type": ["A", "AAAA"], "server": "dns-fakeip"]

    private func config(route: [[String: Any]], dns: [[String: Any]]?) -> String {
        var names: [String: Any] = ["servers": [["type": "https", "tag": "dns-remote"], ["type": "udp", "tag": "dns-direct"]]]
        if let dns { names["rules"] = dns }
        return JSON.string([
            "dns": names,
            "outbounds": [["type": "selector", "tag": "select"], ["type": "direct", "tag": "direct"]],
            "route": ["rules": route, "final": "select"],
        ])
    }

    private func rules(_ text: String, _ part: String) throws -> [[String: Any]] {
        let root = try XCTUnwrap(JSON.object(text))
        return try XCTUnwrap((root[part] as? [String: Any])?["rules"] as? [[String: Any]])
    }

    private func isTime(_ rule: [String: Any]) -> Bool { rule["port"] as? Int == 123 && rule.count == 4 }

    /// FakeDNS, and the names of UDP flows resolved through the tunnel by a rule of the route (a config of the user's own).
    func testTimeGoesDirectAheadOfTheResolveThroughTheTunnel() throws {
        let out = ConfigTransforms.timePastTunnel(config(route: [sniff, hijack, resolve], dns: [noHints, fake]))
        let route = try rules(out, "route")
        XCTAssertEqual(route.map { $0.str("action") }, ["sniff", "hijack-dns", "route", "resolve"])
        XCTAssertTrue(isTime(route[2]))
        let dns = try rules(out, "dns")
        XCTAssertEqual(dns[0].str("server"), "dns-direct")
        XCTAssertEqual((dns[0]["domain"] as? [String])?.first, "time.apple.com")
        XCTAssertEqual(dns.last?.str("server"), "dns-fakeip")
    }

    func testAProfileThatRefusesUdpKeepsItsOneTimeRule() throws {
        let out = ConfigTransforms.timePastTunnel(config(route: [sniff, hijack, time, refusal], dns: nil))
        let route = try rules(out, "route")
        XCTAssertEqual(route.filter(isTime).count, 1)
        XCTAssertEqual(route.last?.str("action"), "reject")
        XCTAssertEqual(try rules(out, "dns").count, 1)
    }

    func testThePinnedNamesOfTheServersStayFirst() throws {
        let pinned: [String: Any] = ["domain": ["a.example"], "server": "dns-hosts"]
        let proxies: [String: Any] = ["outbound": "any", "server": "dns-direct"]
        let dns = try rules(ConfigTransforms.timePastTunnel(config(route: [sniff, hijack], dns: [pinned, proxies, fake])), "dns")
        XCTAssertEqual(dns[0].str("server"), "dns-hosts")
        XCTAssertEqual(dns[1].str("outbound"), "any")
        XCTAssertNotNil(dns[2]["domain_suffix"])
        XCTAssertEqual(dns[3].str("server"), "dns-fakeip")
    }

    func testRussiaDirectAppliesAfterIt() throws {
        let out = RussiaDirect.apply(
            ConfigTransforms.timePastTunnel(config(route: [sniff, hijack, resolve], dns: [noHints, fake])),
            RussiaDirect.Options()
        )
        XCTAssertTrue(out.applied, out.state)
        XCTAssertEqual(try rules(out.json, "route").filter(isTime).count, 1)
        XCTAssertEqual(try rules(out.json, "dns")[0].str("server"), "dns-direct")
    }

    /// A config imported as it is, with no outbound or server of these names, is not ours to change.
    func testAForeignConfigIsLeftAlone() {
        let foreign = #"{"dns":{"servers":[{"tag":"google"}]},"outbounds":[{"tag":"direct"}],"route":{"rules":[]}}"#
        XCTAssertEqual(ConfigTransforms.timePastTunnel(foreign), foreign)
        XCTAssertEqual(ConfigTransforms.timePastTunnel("not json"), "not json")
    }
}
