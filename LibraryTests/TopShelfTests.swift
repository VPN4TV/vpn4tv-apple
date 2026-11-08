@testable import Library
import Foundation
import XCTest

/// VPN4TV: Apple TV's Top Shelf (TopShelfExtension): its cards' link, which
/// any app can open, the order and the number of the cards, the servers the
/// app takes from a key's configuration, and the snapshot the app keeps for
/// the extension.
final class TopShelfTests: XCTestCase {
    // MARK: - the link

    func testLinkRoundTrips() throws {
        for name in ["GB85 · 960663", "FR10T h3 · 960663", "auto", "a&b=c+d #1/2?", "Café 1", "🇩🇪 Berlin"] {
            let url = try XCTUnwrap(VPN4TVConnectLink.url(server: name), name)
            XCTAssertEqual(url.scheme, "vpn4tv")
            XCTAssertEqual(url.host, "connect")
            XCTAssertEqual(VPN4TVConnectLink.server(in: url), name)
        }
        XCTAssertEqual(
            VPN4TVConnectLink.url(server: "GB85 · 960663")?.absoluteString,
            "vpn4tv://connect?server=GB85%20%C2%B7%20960663"
        )
    }

    func testOtherLinksNameNoServer() throws {
        XCTAssertNil(VPN4TVConnectLink.url(server: ""))
        XCTAssertNil(VPN4TVConnectLink.url(server: String(repeating: "A", count: 600)))
        for link in [
            "vpn4tv://connect",
            "vpn4tv://connect?server=",
            "vpn4tv://connect?server=A&server=B",
            "vpn4tv://connect?server=A&key=B",
            "vpn4tv://connect?name=A",
            "vpn4tv://connect/extra?server=A",
            "vpn4tv://servers?server=A",
            "sing-box://connect?server=A",
            "https://connect?server=A",
        ] {
            XCTAssertNil(VPN4TVConnectLink.server(in: try XCTUnwrap(URL(string: link))), link)
        }
        XCTAssertEqual(VPN4TVConnectLink.server(in: try XCTUnwrap(URL(string: "VPN4TV://Connect/?server=A"))), "A")
    }

    /// The iPhone and the iPad take vpn4tv:// links to screens and key links:
    /// a card's link is neither.
    func testCardLinkIsNoScreenAndNoKey() throws {
        let url = try XCTUnwrap(VPN4TVConnectLink.url(server: "GB85 · 960663"))
        XCTAssertNil(VPN4TVDeepLink(url))
        XCTAssertNil(ProxyParser.decodeVpn4tvLink(url.absoluteString))
    }

    // MARK: - the cards

    private let servers = ["auto", "AL10 · 1", "DE5 · 1", "FR10T · 1", "GB85 · 1"]

    func testCardsAutoThenLastThenTheRest() {
        var snapshot = VPN4TVTopShelfSnapshot(servers: servers, selected: "FR10T · 1")
        XCTAssertEqual(snapshot.cardTags, ["auto", "FR10T · 1", "AL10 · 1", "DE5 · 1", "GB85 · 1"])
        snapshot.selected = "auto"
        XCTAssertEqual(snapshot.cardTags, servers)
        // Another key's server, recorded before a switch of key.
        snapshot.selected = "US39MO · 2"
        XCTAssertNil(snapshot.currentServer)
        XCTAssertEqual(snapshot.cardTags, servers)
        // A key without «Авто»; a name twice in the selector.
        snapshot = VPN4TVTopShelfSnapshot(servers: ["A", "B", "C", "B"], selected: "C")
        XCTAssertEqual(snapshot.cardTags, ["C", "A", "B"])
    }

    func testRowOnlyWhenFullAndNotExpired() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertFalse(VPN4TVTopShelfSnapshot().showsCards(at: now))
        XCTAssertFalse(VPN4TVTopShelfSnapshot(servers: ["auto", "A", "B"]).showsCards(at: now))
        XCTAssertTrue(VPN4TVTopShelfSnapshot(servers: ["auto", "A", "B", "C"]).showsCards(at: now))
        XCTAssertTrue(VPN4TVTopShelfSnapshot(servers: servers, expires: now.addingTimeInterval(60)).showsCards(at: now))
        XCTAssertFalse(VPN4TVTopShelfSnapshot(servers: servers, expires: now.addingTimeInterval(-60)).showsCards(at: now))
        let many = (1 ... 300).map { "S\($0)" }
        XCTAssertEqual(VPN4TVTopShelfSnapshot(servers: many).cardTags.count, VPN4TVTopShelfSnapshot.maximumCards)
    }

    func testServerLabelAsHomeNamesIt() {
        func label(_ snapshot: VPN4TVTopShelfSnapshot) -> String? {
            snapshot.serverLabel(auto: "Авто (лучший)") { "Авто — \($0)" }
        }
        XCTAssertEqual(label(VPN4TVTopShelfSnapshot(servers: servers, selected: "auto", autoPick: "GB85 · 1")), "Авто — GB85 · 1")
        XCTAssertEqual(label(VPN4TVTopShelfSnapshot(servers: servers, selected: "auto")), "Авто (лучший)")
        XCTAssertEqual(label(VPN4TVTopShelfSnapshot(servers: servers, selected: "DE5 · 1")), "DE5 · 1")
        XCTAssertNil(label(VPN4TVTopShelfSnapshot(servers: servers, selected: "US39MO · 2")))
        XCTAssertNil(label(VPN4TVTopShelfSnapshot(servers: servers)))
    }

    func testFlagsByTheNamesPrefix() {
        XCTAssertEqual(VPN4TVTopShelfSnapshot.countryCode(of: "GB85 · 960663"), "GB")
        XCTAssertEqual(VPN4TVTopShelfSnapshot.countryCode(of: "AL10MOBILE · 960663"), "AL")
        XCTAssertEqual(VPN4TVTopShelfSnapshot.countryCode(of: "FR10T h3 · 960663"), "FR")
        XCTAssertEqual(VPN4TVTopShelfSnapshot.countryCode(of: "DE-1"), "DE")
        XCTAssertEqual(VPN4TVTopShelfSnapshot.countryCode(of: "NL"), "NL")
        XCTAssertEqual(VPN4TVTopShelfSnapshot.countryCode(of: "🇩🇪 Berlin"), "DE")
        XCTAssertNil(VPN4TVTopShelfSnapshot.countryCode(of: "auto"))
        XCTAssertNil(VPN4TVTopShelfSnapshot.countryCode(of: "Germany 1"))
        XCTAssertNil(VPN4TVTopShelfSnapshot.countryCode(of: "USA1"))
        XCTAssertNil(VPN4TVTopShelfSnapshot.countryCode(of: "D"))
    }

    // MARK: - the key's servers

    func testServersOfTheSelectSelector() {
        let config = """
        {"outbounds": [
            {"type": "urltest", "tag": "auto", "outbounds": ["A · 1", "B · 1"]},
            {"type": "selector", "tag": "other", "outbounds": ["direct"]},
            {"type": "selector", "tag": "select", "outbounds": ["auto", "A · 1", "B · 1"], "default": "auto"},
            {"type": "direct", "tag": "direct"}
        ]}
        """
        XCTAssertEqual(VPN4TVTopShelf.servers(inConfig: config), ["auto", "A · 1", "B · 1"])
        let firstSelector = """
        {"outbounds": [{"type": "selector", "tag": "proxy", "outbounds": ["X", "Y"]}]}
        """
        XCTAssertEqual(VPN4TVTopShelf.servers(inConfig: firstSelector), ["X", "Y"])
        XCTAssertNil(VPN4TVTopShelf.servers(inConfig: #"{"outbounds": [{"type": "direct", "tag": "direct"}]}"#))
        XCTAssertNil(VPN4TVTopShelf.servers(inConfig: "not json"))
    }

    // MARK: - the snapshot

    func testSnapshotKeptOnceAndReadBack() throws {
        let suite = "vpn4tv.tests.topShelf.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(VPN4TVTopShelfSnapshot.load(from: defaults))
        var snapshot = VPN4TVTopShelfSnapshot(
            servers: servers, selected: "auto", autoPick: "GB85 · 1", state: .connected,
            expires: Date(timeIntervalSince1970: 1_900_000_000)
        )
        XCTAssertTrue(snapshot.save(to: defaults))
        XCTAssertFalse(snapshot.save(to: defaults), "unchanged: the system is not told again")
        XCTAssertEqual(VPN4TVTopShelfSnapshot.load(from: defaults), snapshot)
        snapshot.state = .disconnected
        XCTAssertTrue(snapshot.save(to: defaults))
        XCTAssertEqual(VPN4TVTopShelfSnapshot.load(from: defaults)?.state, .disconnected)
    }
}
