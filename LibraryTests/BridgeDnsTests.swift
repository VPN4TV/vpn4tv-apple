@testable import Library
import Foundation
import XCTest

/// The DNS servers handed to the Outline and AmneziaWG bridges at start. Port of BridgeDnsTest.kt.
final class BridgeDnsTests: XCTestCase {
    func testTheServersAreForeignIpsInPreferenceOrder() {
        let servers = DnsProviders.bridgeDnsServers
        XCTAssertEqual(servers, ["9.9.9.9", "149.112.112.112", "8.8.8.8", "1.1.1.1"])
        let lastResort = DnsProviders.providers.filter(\.lastResort).flatMap(\.udpIps)
        XCTAssertFalse(lastResort.isEmpty)
        XCTAssertFalse(servers.contains(where: lastResort.contains))
        // IP addresses only: a name would need the resolver this replaces.
        XCTAssertTrue(servers.allSatisfy { $0.range(of: #"^\d+\.\d+\.\d+\.\d+$"#, options: .regularExpression) != nil })
    }

    func testEverySidecarGetsThemAtTheTopNextToThePassword() throws {
        for sidecar in ["mixed.json.outline.json", "mixed.json.wg.json", "outline-udpdns.json.outline.json"] {
            let text = try XCTUnwrap(Fixtures.text("config-upgrade/\(sidecar)"), sidecar)
            let out = jsonObject(BridgeDns.applyToEndpoints(BridgeAuth.applyToEndpoints(text)))
            XCTAssertEqual(strings(out["dns"]), DnsProviders.bridgeDnsServers, sidecar)
            let endpoints = out.objects("endpoints")
            let original = jsonObject(text).objects("endpoints")
            XCTAssertEqual(original.count, endpoints.count)
            for (i, endpoint) in endpoints.enumerated() where i < original.count {
                XCTAssertNil(endpoint["dns"])
                XCTAssertEqual(endpoint["password"] as? String, BridgeAuth.password)
                XCTAssertEqual(endpoint["port"] as? Int, original[i]["port"] as? Int)
            }
        }
    }

    func testASidecarThatNamesItsOwnServersKeepsThem() {
        let text = #"{"dns":["192.0.2.53"],"endpoints":[{"url":"ss://x@192.0.2.10:8388","port":31000}]}"#
        XCTAssertEqual(BridgeDns.applyToEndpoints(text), text)
        XCTAssertEqual(BridgeDns.applyToEndpoints(text, servers: []), text)
        let bare = #"{"endpoints":[]}"#
        XCTAssertEqual(BridgeDns.applyToEndpoints(bare, servers: []), bare)
    }
}
