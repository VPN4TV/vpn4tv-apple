@testable import Library
import XCTest

/// VPN4TV: the server list of the iPhone and the iPad (VPN4TVServerSections):
/// its order by name or by latency, its sections by the country of the names'
/// prefix, and its search. The names stay whole, their « · <id>» included.
final class ServerSectionsTests: XCTestCase {
    private let tags = [
        "auto", "US39MO · 960663", "DE92MOBILE · 960663", "DE10T · 960663",
        "NL5 · 960663", "Server X", "AL1 · 960663",
    ]

    /// Fixed names: the test does not hang on the system's language.
    private func country(_ code: String) -> String? {
        ["US": "United States", "DE": "Germany", "NL": "Netherlands", "AL": "Albania"][code]
    }

    func testByNameCountriesThenServers() {
        let order = VPN4TVServerSections.order(tags, delays: [:], sort: .name, countryName: country)
        XCTAssertEqual(order, [
            "auto", "AL1 · 960663", "DE10T · 960663", "DE92MOBILE · 960663",
            "NL5 · 960663", "US39MO · 960663", "Server X",
        ])
        let sections = VPN4TVServerSections.sections(order, query: "")
        XCTAssertEqual(sections.map(\.kind), [.auto, .country("AL"), .country("DE"), .country("NL"), .country("US"), .other(titled: true)])
        XCTAssertEqual(sections[2].tags, ["DE10T · 960663", "DE92MOBILE · 960663"])
    }

    func testByLatencyFastestFirstSilentLast() {
        let delays: [String: UInt16] = [
            "auto": 80, "US39MO · 960663": 120, "DE92MOBILE · 960663": 80, "DE10T · 960663": 300,
            "NL5 · 960663": 0, "Server X": 90,
        ]
        let order = VPN4TVServerSections.order(tags, delays: delays, sort: .latency, countryName: country)
        XCTAssertEqual(order, [
            "auto", "DE92MOBILE · 960663", "Server X", "US39MO · 960663", "DE10T · 960663",
            "AL1 · 960663", "NL5 · 960663",
        ])
        // The countries by their fastest server; the servers without one last.
        let sections = VPN4TVServerSections.sections(order, query: "")
        XCTAssertEqual(sections.map(\.kind), [.auto, .country("DE"), .country("US"), .country("AL"), .country("NL"), .other(titled: true)])
        XCTAssertEqual(sections[1].tags, ["DE92MOBILE · 960663", "DE10T · 960663"])
    }

    func testSearchByNameCountryOrAuto() {
        let order = VPN4TVServerSections.order(tags, delays: [:], sort: .name, countryName: country)
        let germany = VPN4TVServerSections.sections(order, query: " germany ")
        XCTAssertEqual(germany.map(\.kind), [.country("DE")])
        XCTAssertEqual(germany.first?.tags, ["DE10T · 960663", "DE92MOBILE · 960663"])
        XCTAssertEqual(VPN4TVServerSections.sections(order, query: "92mob").flatMap(\.tags), ["DE92MOBILE · 960663"])
        XCTAssertEqual(VPN4TVServerSections.sections(order, query: "server").map(\.kind), [.other(titled: true)])
        XCTAssertEqual(VPN4TVServerSections.sections(order, query: "Auto").map(\.kind), [.auto])
        XCTAssertTrue(VPN4TVServerSections.sections(order, query: "zzz").isEmpty)
    }

    /// A key whose names tell no country: one plain list, no heading.
    func testNoCountryOnePlainList() {
        let sections = VPN4TVServerSections.sections(["auto", "Server B", "Server A"], query: "")
        XCTAssertEqual(sections.map(\.kind), [.auto, .other(titled: false)])
        XCTAssertEqual(VPN4TVServerSections.order(["Server 10", "Server 2", "auto"], delays: [:], sort: .name), ["auto", "Server 2", "Server 10"])
    }

    func testFlag() {
        XCTAssertEqual(VPN4TVServers.flag(ofCode: "DE"), "🇩🇪")
        XCTAssertEqual(VPN4TVServers.flag(ofCode: "us"), "🇺🇸")
        XCTAssertEqual(VPN4TVServers.flag(ofCode: "D1"), "")
    }

    func testAMenuHasCountriesOnlyWhereThereAreSeveral() {
        let menu = VPN4TVServerSections.menu(tags, countryName: country)
        XCTAssertEqual(menu.map(\.kind), [.auto, .country("AL"), .country("DE"), .country("NL"), .country("US"), .other(titled: true)])
        let one = VPN4TVServerSections.menu(["DE2", "auto", "DE1"], countryName: country)
        XCTAssertEqual(one.map(\.kind), [.auto, .other(titled: false)])
        XCTAssertEqual(one[1].tags, ["DE1", "DE2"])
        XCTAssertEqual(VPN4TVServerSections.menu(["b", "a"], countryName: country).map(\.tags), [["a", "b"]])
        XCTAssertEqual(VPN4TVServerSections.menu([]), [])
    }

    func testTheFastestOfACountry() {
        let servers = ["DE1", "DE2", "DE3"]
        XCTAssertEqual(VPN4TVServerSections.fastest(servers, delays: ["DE1": 90, "DE2": 40, "DE3": 0]), "DE2")
        XCTAssertEqual(VPN4TVServerSections.fastest(servers, delays: [:]), "DE1")
        XCTAssertNil(VPN4TVServerSections.fastest([], delays: [:]))
    }
}
