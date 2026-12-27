@testable import Library
import Foundation
import XCTest

/// Port of OutboundSkipTest.kt.
final class OutboundSkipTests: XCTestCase {
    private func config(_ servers: [String], default chosen: String? = nil) -> String {
        var select: [String: Any] = ["type": "selector", "tag": "select", "outbounds": ["auto"] + servers]
        if let chosen { select["default"] = chosen }
        var outbounds: [[String: Any]] = [["type": "urltest", "tag": "auto", "outbounds": servers], select]
        outbounds += servers.map { ["type": "vless", "tag": $0, "server": "192.0.2.1"] }
        outbounds.append(["type": "direct", "tag": "direct"])
        return BridgeAuth.serialize(["outbounds": outbounds, "route": ["final": "select"]])!
    }

    private func outbounds(_ config: String) -> [[String: Any]] {
        JSON.object(config)?.objArr("outbounds") ?? []
    }

    private func tags(_ config: String) -> [String] {
        outbounds(config).map { $0.str("tag") }
    }

    private func members(_ config: String, _ group: String) -> [String] {
        (outbounds(config).first { $0.str("tag") == group }?["outbounds"] as? [String]) ?? []
    }

    func testTheCoresErrorNamesTheOutboundByItsNumber() {
        XCTAssertEqual(OutboundSkip.failedIndex("create service: initialize outbound[3]: invalid public_key"), 3)
        XCTAssertEqual(OutboundSkip.failedIndex("initialize outbound[12]: decode short_id: encoding/hex: odd length hex string"), 12)
        XCTAssertNil(OutboundSkip.failedIndex("start service: start inbound/tun[tun-in]: permission denied"))
        XCTAssertNil(OutboundSkip.failedIndex(""))
        XCTAssertEqual(OutboundSkip.reason("create service: initialize outbound[3]: invalid public_key"), "invalid public_key")
    }

    func testTheSecondServerOfReport3UAWQNGoesWithItsPlacesInBothGroups() throws {
        // outbounds: 0 auto, 1 select, 2 first server, 3 second server, as ConfigGenerator lays them out.
        let result = try XCTUnwrap(OutboundSkip.without(config(["A", "B", "C"]), index: 3))
        XCTAssertEqual(result.tag, "B")
        XCTAssertEqual(tags(result.config), ["auto", "select", "A", "C", "direct"])
        XCTAssertEqual(members(result.config, "auto"), ["A", "C"])
        XCTAssertEqual(members(result.config, "select"), ["auto", "A", "C"])
        XCTAssertEqual(JSON.object(result.config)?.obj("route")?.str("final"), "select", "the rest of the config stays")
    }

    func testAGroupDirectOrANumberPastTheEndIsNotLeftOut() {
        let c = config(["A", "B"])
        XCTAssertNil(OutboundSkip.without(c, index: 0))
        XCTAssertNil(OutboundSkip.without(c, index: 1))
        XCTAssertNil(OutboundSkip.without(c, index: 4))
        XCTAssertNil(OutboundSkip.without(c, index: 9))
        XCTAssertNil(OutboundSkip.without(c, index: -1))
        XCTAssertNil(OutboundSkip.without("not json", index: 2))
    }

    func testTheLastServerStaysAStartWithNothingToGoThroughIsNoStart() {
        XCTAssertNil(OutboundSkip.without(config(["A"]), index: 2))
    }

    func testTheChosenDefaultGoesWithItsServer() throws {
        let gone = try XCTUnwrap(OutboundSkip.without(config(["A", "B"], default: "B"), index: 3))
        XCTAssertNil(outbounds(gone.config)[1]["default"])
        let kept = try XCTUnwrap(OutboundSkip.without(config(["A", "B"], default: "A"), index: 3))
        XCTAssertEqual(outbounds(kept.config)[1].str("default"), "A")
    }

    func testARefusalAtTheReadingStageNamesTheServerToo() {
        // The words of the core itself, taken from a running client on 2026-12-27.
        let transport = "decode config: outbounds[3].transport: unknown transport type: xhttp"
        XCTAssertEqual(OutboundSkip.failedIndex(transport), 3)
        XCTAssertEqual(OutboundSkip.reason(transport), "transport: unknown transport type: xhttp")
        XCTAssertEqual(OutboundSkip.reason("decode config: outbounds[12]: unknown outbound type: nosuchtype"), "unknown outbound type: nosuchtype")
        XCTAssertNil(OutboundSkip.failedIndex("decode config: duplicate outbound/endpoint tag: auto"))
        XCTAssertNil(OutboundSkip.failedIndex("decode config: inbounds[0].address: bad"))
        XCTAssertEqual(OutboundSkip.reason("another error"), "another error")
    }

    func testServersGoOneByOneTheNumbersFollowTheShortenedConfig() throws {
        let first = try XCTUnwrap(OutboundSkip.without(config(["A", "B", "C", "D"]), index: 3))
        let second = try XCTUnwrap(OutboundSkip.without(first.config, index: 3))
        XCTAssertEqual([first.tag, second.tag], ["B", "C"])
        XCTAssertEqual(tags(second.config), ["auto", "select", "A", "D", "direct"])
    }

    func testAServerNamedAsOneOfOurOwnOutboundsGetsAnotherName() throws {
        let generated = try ConfigGenerator.generateFull([proxy("auto"), proxy("select"), proxy("direct"), proxy("Good")]).singbox
        XCTAssertEqual(tags(generated), ["auto", "select", "auto_2", "select_2", "direct_2", "Good", "direct"])
        XCTAssertEqual(members(generated, "auto"), ["auto_2", "select_2", "direct_2", "Good"])
    }

    // MARK: - the check when a key is added or refreshed

    private func proxy(_ tag: String, method: String = "aes-128-gcm") -> ProxyConfig {
        ProxyConfig(tag: tag, type: "shadowsocks", server: "192.0.2.1", serverPort: 8388, outbound: [
            "type": "shadowsocks", "tag": tag, "server": "192.0.2.1", "server_port": 8388, "method": method, "password": "password",
        ])
    }

    /// A check as the core's: refuses the first server whose method is «bogus», by its number in the config.
    private func refusingBogus(_ config: String) -> NSError? {
        let all = JSON.object(config)?.objArr("outbounds") ?? []
        guard let index = all.firstIndex(where: { $0.str("method") == "bogus" }) else { return nil }
        return NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "initialize outbound[\(index)]: unknown method: bogus"])
    }

    func testThePlaceAmongTheServersIsThePlaceInTheGeneratorsInput() throws {
        let generated = try ConfigGenerator.generateFull([proxy("A"), proxy("B"), proxy("C")]).singbox
        let all = try XCTUnwrap(JSON.object(generated)?.objArr("outbounds"))
        for (place, tag) in ["A", "B", "C"].enumerated() {
            let index = try XCTUnwrap(all.firstIndex { $0.str("tag") == tag })
            XCTAssertEqual(OutboundSkip.serverPosition(generated, index: index), place, tag)
        }
        for group in ["auto", "select", "direct"] {
            let index = try XCTUnwrap(all.firstIndex { $0.str("tag") == group })
            XCTAssertNil(OutboundSkip.serverPosition(generated, index: index), group)
        }
        XCTAssertNil(OutboundSkip.serverPosition(generated, index: all.count))
    }

    func testAKeyIsKeptWithoutTheServersTheCoreRefuses() throws {
        let made = try OutboundSkip.generate([proxy("A"), proxy("B", method: "bogus"), proxy("C"), proxy("D", method: "bogus")], check: refusingBogus)
        XCTAssertEqual(made.proxies.map(\.tag), ["A", "C"])
        XCTAssertEqual(made.leftOut, [.init(tag: "B", reason: "unknown method: bogus"), .init(tag: "D", reason: "unknown method: bogus")])
        XCTAssertEqual(members(made.config.singbox, "auto"), ["A", "C"])
        XCTAssertEqual(members(made.config.singbox, "select"), ["auto", "A", "C"])
        XCTAssertFalse(made.config.singbox.contains("bogus"))
    }

    func testTwoServersOfOneNameTheSecondRefused() throws {
        // The generator renames the second «A»; the one that goes is found by its place, not its name.
        let made = try OutboundSkip.generate([proxy("A"), proxy("A", method: "bogus"), proxy("B")], check: refusingBogus)
        XCTAssertEqual(made.proxies.map(\.tag), ["A", "B"])
        XCTAssertEqual(made.proxies.map { $0.outbound.str("method") }, ["aes-128-gcm", "aes-128-gcm"])
    }

    func testAKeyTheCoreTakesIsGeneratedOnce() throws {
        var checks = 0
        let made = try OutboundSkip.generate([proxy("A"), proxy("B")]) { _ in checks += 1; return nil }
        XCTAssertEqual(checks, 1)
        XCTAssertEqual(made.proxies.map(\.tag), ["A", "B"])
        XCTAssertTrue(made.leftOut.isEmpty)
        XCTAssertEqual(made.config.singbox, try ConfigGenerator.generateFull([proxy("A"), proxy("B")]).singbox)
    }

    func testTheOnlyServerAnotherErrorAndTooManyAreToldAsTheyCame() {
        XCTAssertThrowsError(try OutboundSkip.generate([proxy("A", method: "bogus")], check: refusingBogus)) {
            XCTAssertEqual($0.localizedDescription, "initialize outbound[2]: unknown method: bogus")
        }
        // Every server refused: the last one is not left out, and its error is the one shown.
        XCTAssertThrowsError(try OutboundSkip.generate([proxy("A", method: "bogus"), proxy("B", method: "bogus")], check: refusingBogus))
        let other = NSError(domain: "test", code: 2, userInfo: [NSLocalizedDescriptionKey: "initialize inbound[0]: something else"])
        XCTAssertThrowsError(try OutboundSkip.generate([proxy("A"), proxy("B")]) { _ in other }) {
            XCTAssertEqual($0.localizedDescription, other.localizedDescription)
        }
        // A group named by the error is no server to leave out.
        let group = NSError(domain: "test", code: 3, userInfo: [NSLocalizedDescriptionKey: "initialize outbound[0]: missing tags"])
        XCTAssertThrowsError(try OutboundSkip.generate([proxy("A"), proxy("B")]) { _ in group })
        let many = (0 ..< OutboundSkip.max + 2).map { proxy("S\($0)", method: "bogus") } + [proxy("Good")]
        XCTAssertThrowsError(try OutboundSkip.generate(many, check: refusingBogus))
        let few = (0 ..< OutboundSkip.max).map { proxy("S\($0)", method: "bogus") } + [proxy("Good")]
        XCTAssertEqual(try OutboundSkip.generate(few, check: refusingBogus).proxies.map(\.tag), ["Good"])
    }

    func testAReadyConfigIsNotCutDownToTheDirectWayOut() throws {
        // sing-box's own example: the server first, then direct, no route.final. Without the server the core makes
        // «direct» the default, and «Connected» would mean everything past the VPN.
        func server(_ tag: String) -> [String: Any] { ["type": "vless", "tag": tag, "server": "192.0.2.1"] }
        func selector(_ tag: String, _ members: [String]) -> [String: Any] { ["type": "selector", "tag": tag, "outbounds": members] }
        func ready(_ final: String?, _ entries: [[String: Any]]) -> String {
            BridgeAuth.serialize(["outbounds": entries, "route": final.map { ["final": $0] } ?? [:]])!
        }
        let direct: [String: Any] = ["type": "direct", "tag": "direct"]
        XCTAssertNil(OutboundSkip.without(ready(nil, [server("proxy"), direct]), index: 0))
        XCTAssertNil(OutboundSkip.without(ready(nil, [server("proxy"), direct, server("spare")]), index: 0))
        XCTAssertNil(OutboundSkip.without(ready("proxy", [server("proxy"), direct]), index: 0))
        XCTAssertNil(OutboundSkip.without(ready("select", [selector("select", ["proxy", "direct"]), server("proxy"), direct]), index: 1))
        XCTAssertNil(OutboundSkip.without(
            ready("select", [selector("select", ["A", "B"]), selector("sites", ["select", "direct"]), server("A"), server("B"), direct]), index: 2
        ))
        XCTAssertNil(OutboundSkip.without(ready("nowhere", [selector("select", ["A", "B"]), server("A"), server("B")]), index: 1))

        // A group of servers alone as the way out goes on without one of them, and keeps the last.
        let first = try XCTUnwrap(OutboundSkip.without(ready(nil, [selector("proxy", ["A", "B"]), server("A"), server("B"), direct]), index: 1))
        XCTAssertEqual(tags(first.config), ["proxy", "B", "direct"])
        XCTAssertNil(OutboundSkip.without(first.config, index: 1))
    }

    func testAServerWithoutANameIsNamedAfterItsAddress() throws {
        let generated = try ConfigGenerator.generateFull([proxy(""), proxy(" "), proxy("Good")]).singbox
        let names = members(generated, "auto")
        XCTAssertEqual(Set(names).count, 3)
        XCTAssertTrue(names.contains("Good") && names.allSatisfy { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
        XCTAssertTrue(Set(tags(generated)).isSuperset(of: names))
    }
}
