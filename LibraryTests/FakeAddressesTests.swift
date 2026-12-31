@testable import Library
import Foundation
import XCTest

/// Port of FakeAddressesTest.kt.
final class FakeAddressesTests: XCTestCase {
    private func config(fakeDns: Bool, ipv6: Bool = true, inbound: String = "tun") -> String {
        var servers: [[String: Any]] = [["type": "https", "tag": "dns-remote"], ["type": "https", "tag": "dns-direct"]]
        var rules: [[String: Any]] = []
        if fakeDns {
            var server: [String: Any] = ["type": "fakeip", "tag": "dns-fakeip", "inet4_range": "198.18.0.0/15"]
            if ipv6 { server["inet6_range"] = "fc00::/18" }
            servers.append(server)
            rules.append(["query_type": ["A", "AAAA"], "server": "dns-fakeip"])
        }
        return BridgeAuth.serialize([
            "inbounds": [["type": inbound]], "dns": ["servers": servers, "rules": rules],
            "experimental": ["cache_file": ["enabled": true]],
        ])!
    }

    private func servers(_ config: String) -> [[String: Any]] {
        (JSON.object(config)?["dns"] as? [String: Any])?.objArr("servers") ?? []
    }

    func testAConfigAfterFakeDnsStillKnowsTheAddressesGivenOut() {
        let addresses = FakeAddresses()
        let with = config(fakeDns: true), without = config(fakeDns: false)
        XCTAssertEqual(addresses.forStart(with, now: 1), with)
        let next = addresses.forStart(without, now: 500)
        XCTAssertEqual(servers(next).last?.str("type"), "fakeip")
        XCTAssertEqual(servers(next).last?.str("inet4_range"), "198.18.0.0/15")
        XCTAssertEqual(servers(next).last?.str("inet6_range"), "fc00::/18")
        let cacheFile = (JSON.object(next)?["experimental"] as? [String: Any])?["cache_file"] as? [String: Any]
        XCTAssertEqual(cacheFile?["store_fakeip"] as? Bool, true)
        // Known, not given out: no rule asks the server.
        XCTAssertNil(FakeAddresses.serverAsked(next))
        // The next one within the hour as well, counted from the end of the config that gave them out.
        XCTAssertEqual(servers(addresses.forStart(without, now: 500 + FakeAddresses.kept)).count, 3)
        XCTAssertEqual(addresses.forStart(without, now: 501 + FakeAddresses.kept), without)
    }

    func testTheServerIsTakenOverAsItWas() {
        // With other ranges the core forgets the names it has given addresses to.
        let addresses = FakeAddresses()
        _ = addresses.forStart(config(fakeDns: true, ipv6: false), now: 1)
        XCTAssertNil(servers(addresses.forStart(config(fakeDns: false), now: 2)).last?["inet6_range"])
    }

    func testWithoutFakeDnsBeforeAndInOtherConfigsNothingChanges() {
        let addresses = FakeAddresses()
        let without = config(fakeDns: false)
        XCTAssertEqual(addresses.forStart(without, now: 1), without)
        _ = addresses.forStart(config(fakeDns: true), now: 2)
        let another = #"{"inbounds":[{"type":"tun"}],"dns":{"servers":[{"address":"tls://1.1.1.1","tag":"google"}]}}"#
        XCTAssertEqual(addresses.forStart(another, now: 3), another)
        let proxy = config(fakeDns: false, inbound: "socks")
        XCTAssertEqual(addresses.forStart(proxy, now: 4), proxy)
    }
}
