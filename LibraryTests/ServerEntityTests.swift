@testable import Library
import Foundation
import XCTest

/// VPN4TV: the servers Siri and the Shortcuts app offer for «Подключить VPN4TV
/// к …» (ServerEntity, VPN4TVServers): read from the key's config while the VPN
/// is off, a country for the usual two-letter prefix, found by a name, a
/// country or «Авто».
final class ServerEntityTests: XCTestCase {
    func testServersComeFromTheSelectSelector() throws {
        let config = try ConfigGenerator.generateFull([
            TestProxies.outline("FR10T · 960663"),
            TestProxies.awg("DE5 · 960663"),
        ]).singbox
        let list = try XCTUnwrap(VPN4TVServers.list(fromConfig: config))
        XCTAssertEqual(list.group, "select")
        XCTAssertEqual(list.tags, ["auto", "FR10T · 960663", "DE5 · 960663"])
    }

    func testFirstSelectorWithoutSelect() throws {
        let config = """
        {"outbounds": [
          {"type": "direct", "tag": "direct"},
          {"type": "selector", "tag": "Proxy", "outbounds": ["a", "b"]},
          {"type": "selector", "tag": "Other", "outbounds": ["c"]}
        ]}
        """
        let list = try XCTUnwrap(VPN4TVServers.list(fromConfig: config))
        XCTAssertEqual(list.group, "Proxy")
        XCTAssertEqual(list.tags, ["a", "b"])
        XCTAssertNil(VPN4TVServers.list(fromConfig: "not json"))
        XCTAssertNil(VPN4TVServers.list(fromConfig: #"{"outbounds": [{"type": "direct", "tag": "direct"}]}"#))
    }

    func testCountryOfTheUsualPrefix() {
        XCTAssertEqual(VPN4TVServers.countryCode(of: "FR10T · 960663"), "FR")
        XCTAssertEqual(VPN4TVServers.countryCode(of: "US39MO · 960663"), "US")
        XCTAssertEqual(VPN4TVServers.countryCode(of: "DE-1"), "DE")
        XCTAssertEqual(VPN4TVServers.countryCode(of: "NL"), "NL")
        XCTAssertEqual(VPN4TVServers.countryCode(of: "🇫🇮 Helsinki"), "FI")
        // Not a prefix: a word, lower case, no region by that code.
        XCTAssertNil(VPN4TVServers.countryCode(of: "Germany 1"))
        XCTAssertNil(VPN4TVServers.countryCode(of: "FRA1"))
        XCTAssertNil(VPN4TVServers.countryCode(of: "fr10"))
        XCTAssertNil(VPN4TVServers.countryCode(of: "QQ1"))
        XCTAssertNil(VPN4TVServers.countryCode(of: "auto"))
        XCTAssertNil(VPN4TVServers.countryName(of: "auto"))
        XCTAssertNotNil(VPN4TVServers.countryName(of: "FR10T · 960663"))
    }

    func testFoundByNameCountryOrAuto() {
        XCTAssertTrue(VPN4TVServers.matches("FR10T · 960663", query: "fr10t"))
        XCTAssertTrue(VPN4TVServers.matches("FR10T · 960663", query: "France"))
        // Another grammatical case of the country: its stem begins the name.
        XCTAssertTrue(VPN4TVServers.matches("FR10T · 960663", query: "Frances"))
        XCTAssertFalse(VPN4TVServers.matches("FR10T · 960663", query: "Germany"))
        XCTAssertTrue(VPN4TVServers.matches("auto", query: "Auto"))
        XCTAssertFalse(VPN4TVServers.matches("auto", query: "France"))
    }

    /// The Mac keeps no record of the server chosen last: only «Авто».
    func testDefaultChoices() {
        XCTAssertEqual(VPN4TVServers.defaultChoices(.init(group: "select", tags: ["auto", "FR10T · 1"])), ["auto"])
        XCTAssertEqual(VPN4TVServers.defaultChoices(.init(group: "Proxy", tags: ["a", "b"])), [])
        XCTAssertEqual(VPN4TVServers.suggestions(.init(group: "select", tags: ["auto", "FR10T · 1", "DE5 · 1"])), ["auto", "FR10T · 1", "DE5 · 1"])
    }
}
