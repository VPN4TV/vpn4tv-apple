@testable import Library
import XCTest

/// Port of BridgeServersTest.kt.
final class BridgeServersTests: XCTestCase {
    private let xray = #"{"inbounds":[{"tag":"vless-in-0","port":41890}],"outbounds":[]}"#
    private let wireproxy = #"{"endpoints":[{"ini":"[Interface]","port":44890}]}"#

    private func profile(_ own: String = "") -> String {
        """
        {"outbounds":[
        {"type":"selector","tag":"select"},{"type":"urltest","tag":"auto"},
        \(own)
        {"type":"vless","tag":"EE1MOBILE","server":"127.0.0.1","server_port":41890},
        {"type":"socks","tag":"EE1AWG","server":"127.0.0.1","server_port":44890},
        {"type":"direct","tag":"direct"}]}
        """
    }

    func testAServerTheCoreReachesItselfIsEnough() {
        let own = #"{"type":"hysteria2","tag":"EE1H","server":"203.0.113.7","server_port":443},"#
        XCTAssertTrue(BridgeServers.othersLeft(profile: profile(own), failed: [xray, wireproxy]))
    }

    func testAServerOfAnotherBridgeIsEnoughUntilThatOneFailsToo() {
        XCTAssertTrue(BridgeServers.othersLeft(profile: profile(), failed: [wireproxy]))
        XCTAssertTrue(BridgeServers.othersLeft(profile: profile(), failed: [xray]))
        XCTAssertFalse(BridgeServers.othersLeft(profile: profile(), failed: [xray, wireproxy]))
    }

    func testAnUnreadableProfileHasNoServers() {
        XCTAssertFalse(BridgeServers.othersLeft(profile: "not a config", failed: [xray]))
        XCTAssertFalse(BridgeServers.othersLeft(profile: #"{"outbounds":[{"type":"direct","tag":"direct"}]}"#, failed: [xray]))
    }
}
