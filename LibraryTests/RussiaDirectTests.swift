@testable import Library
import Foundation
import XCTest

/// RussiaDirect.apply, JSON in → JSON out. Port of RussiaDirectTest.kt, on its
/// fixtures (Fixtures/russia-direct): what Android's own parser,
/// ConfigGenerator and BoxService transforms produce from made-up links, so
/// they carry Android's tun guard and bridge host; keys and hosts in them are fake.
///
/// Set RUSSIA_DIRECT_OUT to a directory to get every output written there for `sing-box check`.
final class RussiaDirectTests: XCTestCase {
    private let sets = RussiaDirect.Sets(
        geosite: "/data/user/0/com.vpn4tv.hiddify/files/rule-set/geosite-category-ru.srs",
        geoip: "/data/user/0/com.vpn4tv.hiddify/files/rule-set/geoip-ru.srs"
    )

    private var on: RussiaDirect.Options {
        RussiaDirect.Options(sets: sets)
    }

    private func fixture(_ name: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        guard let text = Fixtures.text("russia-direct/\(name).json") else {
            XCTFail("fixture \(name)", file: file, line: line)
            return ""
        }
        return text
    }

    private func apply(_ name: String, _ options: RussiaDirect.Options) -> ([String: Any], RussiaDirect.Result) {
        let result = RussiaDirect.apply(fixture(name), options)
        if let dir = ProcessInfo.processInfo.environment["RUSSIA_DIRECT_OUT"] {
            let suffix: String
            if let reason = options.offReason {
                suffix = "off-\(reason)"
            } else if options.sets == nil {
                suffix = "suffixes"
            } else if options.dnsRuFallback {
                suffix = "dns-direct"
            } else {
                suffix = "on"
            }
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? JSON.string(jsonObject(result.json)).write(toFile: "\(dir)/\(name).\(suffix).json", atomically: true, encoding: .utf8)
        }
        return (jsonObject(result.json), result)
    }

    private func isTorrent(_ rule: [String: Any]) -> Bool {
        strings(rule["protocol"]) == ["bittorrent"] && rule["outbound"] as? String == "direct"
    }

    private func isOurLogical(_ rule: [String: Any]) -> Bool {
        rule["type"] as? String == "logical"
            && rule.objects("rules").contains { $0["domain_suffix"] != nil && !($0["invert"] as? Bool ?? false) }
    }

    /// M: the Russian names; with sets, geosite-category-ru or the suffixes.
    private func assertM(_ m: [String: Any], _ withSets: Bool, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(strings(m["domain_suffix"]), RussiaDirectLists.suffixes, file: file, line: line)
        if withSets {
            XCTAssertEqual(strings(m["rule_set"]), [RussiaDirectLists.geosite.tag], file: file, line: line)
        } else {
            XCTAssertNil(m["rule_set"], file: file, line: line)
        }
        XCTAssertFalse(m["invert"] as? Bool ?? false, file: file, line: line)
    }

    /// E: not an exception.
    private func assertE(_ e: [String: Any], _ extra: [String] = [], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(e["invert"] as? Bool, true, file: file, line: line)
        var expected: [String] = []
        for name in RussiaDirectLists.exceptions + extra where !expected.contains(name) {
            expected.append(name)
        }
        XCTAssertEqual(strings(e["domain_suffix"]), expected, file: file, line: line)
    }

    /// The two DNS rules and the route rules of a full block, and what must not change around them.
    private func assertBlock(_ input: [String: Any], _ out: [String: Any], withSets: Bool, dnsServer: String = "dns-ru",
                             extra: [String] = [], file: StaticString = #filePath, line: UInt = #line)
    {
        // DNS servers: as before, dns-ru last (TCP to Yandex, no detour); dns-remote stays first.
        let inServers = dnsServers(input)
        let outServers = dnsServers(out)
        XCTAssertEqual(outServers.first?["tag"] as? String, "dns-remote", file: file, line: line)
        if dnsServer == "dns-ru" {
            XCTAssertEqual(outServers.count, inServers.count + 1, file: file, line: line)
            for i in inServers.indices where i < outServers.count {
                XCTAssertTrue(same(inServers[i], outServers[i]), file: file, line: line)
            }
            let ru = outServers.last ?? [:]
            XCTAssertEqual(ru["tag"] as? String, "dns-ru", file: file, line: line)
            XCTAssertEqual(ru["type"] as? String, "tcp", file: file, line: line)
            XCTAssertEqual(ru["server"] as? String, "77.88.8.8", file: file, line: line)
            XCTAssertNil(ru["detour"], file: file, line: line)
        } else {
            XCTAssertEqual(outServers.count, inServers.count, file: file, line: line)
            XCTAssertFalse(outServers.contains { $0["tag"] as? String == "dns-ru" }, file: file, line: line)
        }

        // DNS rules: ours go right before the HTTPS/SVCB reject and the fakeip rule, or last.
        let inRules = dnsRules(input)
        let outRules = dnsRules(out)
        guard outRules.count == inRules.count + 2 else {
            return XCTFail("\(outRules.count) DNS rules, expected \(inRules.count + 2)", file: file, line: line)
        }
        let at = inRules.firstIndex { $0["server"] as? String == "dns-fakeip" || $0["action"] as? String == "reject" } ?? inRules.count
        for i in 0 ..< at {
            XCTAssertTrue(same(inRules[i], outRules[i]), file: file, line: line)
        }
        for i in at ..< inRules.count {
            XCTAssertTrue(same(inRules[i], outRules[i + 2]), file: file, line: line)
        }
        let empty = outRules[at]
        XCTAssertEqual(empty["action"] as? String, "predefined", file: file, line: line)
        XCTAssertNil(empty["rcode"], file: file, line: line)
        let emptyParts = empty.objects("rules")
        guard emptyParts.count == 3 else { return XCTFail("\(emptyParts.count) parts", file: file, line: line) }
        XCTAssertEqual(strings(emptyParts[0]["query_type"]), ["AAAA", "HTTPS", "SVCB"], file: file, line: line)
        assertM(emptyParts[1], withSets, file: file, line: line)
        assertE(emptyParts[2], extra, file: file, line: line)
        let resolve = outRules[at + 1]
        XCTAssertEqual(resolve["action"] as? String, "route", file: file, line: line)
        XCTAssertEqual(resolve["server"] as? String, dnsServer, file: file, line: line)
        let resolveParts = resolve.objects("rules")
        guard resolveParts.count == 2 else { return XCTFail("\(resolveParts.count) parts", file: file, line: line) }
        assertM(resolveParts[0], withSets, file: file, line: line)
        assertE(resolveParts[1], extra, file: file, line: line)

        // Route: everything as before, then torrents, names, addresses.
        let inRoute = routeRules(input)
        let outRoute = routeRules(out)
        guard outRoute.count == inRoute.count + (withSets ? 3 : 2) else {
            return XCTFail("\(outRoute.count) route rules, expected \(inRoute.count + (withSets ? 3 : 2))", file: file, line: line)
        }
        for i in inRoute.indices {
            XCTAssertTrue(same(inRoute[i], outRoute[i]), file: file, line: line)
        }
        XCTAssertTrue(isTorrent(outRoute[inRoute.count]), file: file, line: line)
        let names = outRoute[inRoute.count + 1]
        XCTAssertEqual(names["outbound"] as? String, "direct", file: file, line: line)
        let nameParts = names.objects("rules")
        guard nameParts.count >= 2 else { return XCTFail("\(nameParts.count) parts", file: file, line: line) }
        assertM(nameParts[0], withSets, file: file, line: line)
        assertE(nameParts[1], extra, file: file, line: line)
        let ruleSets = (out["route"] as? [String: Any])?["rule_set"] as? [Any]
        if withSets {
            let addresses = outRoute[inRoute.count + 2]
            XCTAssertEqual(addresses["outbound"] as? String, "direct", file: file, line: line)
            let parts = addresses.objects("rules")
            guard parts.count >= 3 else { return XCTFail("\(parts.count) parts", file: file, line: line) }
            XCTAssertEqual(strings(parts[0]["rule_set"]), [RussiaDirectLists.geoip.tag], file: file, line: line)
            assertE(parts[1], extra, file: file, line: line)
            XCTAssertEqual(parts[2]["ip_version"] as? Int, 4, file: file, line: line)
            XCTAssertNotNil(ruleSets, file: file, line: line)
            let local = (ruleSets ?? []).compactMap { $0 as? [String: Any] }
            XCTAssertEqual(local.map { $0["tag"] as? String ?? "" }, [RussiaDirectLists.geosite.tag, RussiaDirectLists.geoip.tag], file: file, line: line)
            XCTAssertTrue(local.allSatisfy { $0["type"] as? String == "local" && $0["format"] as? String == "binary" }, file: file, line: line)
            XCTAssertEqual(local.map { $0["path"] as? String ?? "" }, [sets.geosite, sets.geoip], file: file, line: line)
        } else {
            XCTAssertNil(ruleSets, file: file, line: line)
            XCTAssertFalse(jsonText(out).contains(RussiaDirectLists.geoip.tag), file: file, line: line)
        }

        // The rest of the config is the input's.
        for (key, value) in input where key != "dns" && key != "route" {
            XCTAssertTrue(same(value, out[key]), "\(key) changed", file: file, line: line)
        }
        let inRouteObject = input["route"] as? [String: Any] ?? [:]
        let outRouteObject = out["route"] as? [String: Any] ?? [:]
        for (key, value) in inRouteObject where key != "rules" {
            XCTAssertTrue(same(value, outRouteObject[key]), "route.\(key) changed", file: file, line: line)
        }
        assertNoRefusedFields(out, file: file, line: line)
    }

    /// What the 1.14 core refuses or warns about must not come from us.
    private func assertNoRefusedFields(_ out: [String: Any], file: StaticString = #filePath, line: UInt = #line) {
        let text = jsonText(out)
        for field in ["download_detour", "http_client", "initial_path", "domain_regex"] {
            XCTAssertFalse(text.contains(field), field, file: file, line: line)
        }
        for rule in dnsRules(out) where isOurLogical(rule) {
            XCTAssertNil(rule["strategy"], file: file, line: line)
            XCTAssertFalse(jsonText(rule).contains(RussiaDirectLists.geoip.tag), file: file, line: line)
        }
    }

    func testOurProfileWithFakeDns() {
        let input = jsonObject(fixture("mixed-fakedns-on"))
        let (out, result) = apply("mixed-fakedns-on", on)
        XCTAssertEqual(result.state, "on")
        XCTAssertTrue(result.applied)
        XCTAssertTrue(result.usesDnsRu)
        assertBlock(input, out, withSets: true)
        // dns-hosts first, the outbound rule next, then ours ahead of the HTTPS/SVCB reject.
        let rules = dnsRules(out)
        guard rules.count >= 6 else { return XCTFail("\(rules.count) DNS rules") }
        XCTAssertEqual(rules[0]["server"] as? String, "dns-hosts")
        XCTAssertEqual(rules[1]["outbound"] as? String, "any")
        XCTAssertEqual(rules[2]["action"] as? String, "predefined")
        XCTAssertEqual(rules[3]["server"] as? String, "dns-ru")
        XCTAssertEqual(rules[4]["action"] as? String, "reject")
        XCTAssertEqual(rules[5]["server"] as? String, "dns-fakeip")
        // The tun guard stays first (Android's OutsideVpnGuard.OUTSIDE, in the
        // fixture), sniff and hijack-dns before the LAN bypass, ours last.
        let route = routeRules(out)
        guard route.count >= 4 else { return XCTFail("\(route.count) route rules") }
        XCTAssertEqual(strings(route[0]["package_name"]), ["!outside-vpn"])
        XCTAssertEqual(route[1]["action"] as? String, "sniff")
        XCTAssertEqual(route[2]["action"] as? String, "hijack-dns")
        XCTAssertTrue(jsonText(route[3]).contains("ip_is_private"))
    }

    func testFakeDnsOffPutsOurDnsRulesLast() {
        let input = jsonObject(fixture("mixed-fakedns-off"))
        let (out, result) = apply("mixed-fakedns-off", on)
        XCTAssertEqual(result.state, "on")
        assertBlock(input, out, withSets: true)
        let rules = dnsRules(out)
        guard rules.count >= 2 else { return XCTFail("\(rules.count) DNS rules") }
        XCTAssertEqual(rules[rules.count - 2]["action"] as? String, "predefined")
        XCTAssertEqual(rules.last?["server"] as? String, "dns-ru")
        XCTAssertFalse(result.json.contains("dns-fakeip"))
    }

    func testProxyModeGetsTheBlockToo() {
        let input = jsonObject(fixture("mixed-proxy-mode"))
        let (out, result) = apply("mixed-proxy-mode", on)
        XCTAssertEqual(result.state, "on")
        assertBlock(input, out, withSets: true)
        XCTAssertEqual(out.objects("inbounds").first?["type"] as? String, "socks")
        XCTAssertFalse(result.json.contains("tun-in"))
    }

    func testTcpBridgesOnlyKeepTheirUdpRuleAndStrategy() {
        let input = jsonObject(fixture("tcp-bridges"))
        let (out, _) = apply("tcp-bridges", on)
        assertBlock(input, out, withSets: true)
        XCTAssertEqual(dns(out)["strategy"] as? String, "ipv4_only")
        let route = routeRules(out)
        XCTAssertTrue(route.contains { $0["network"] as? String == "udp" && $0["outbound"] as? String == "direct" })
        // Bridges stay socks outbounds on loopback with their own settings
        // (Android's bridge host, as in the fixture).
        let socks = out.objects("outbounds").filter { $0["type"] as? String == "socks" }
        XCTAssertEqual(socks.count, 4)
        XCTAssertTrue(socks.allSatisfy { $0["server"] as? String == "127.0.0.127" && $0["bind_interface"] as? String == "lo" })
    }

    /// tcp-bridges as the generator writes it now for olcRTC / TrustTunnel only: UDP refused.
    private func tcpOnlyBridges() -> String {
        jsonText(editingRouteRules(jsonObject(fixture("tcp-bridges"))) { rules in
            for i in rules.indices where rules[i]["network"] as? String == "udp" {
                rules[i]["outbound"] = nil
                rules[i]["action"] = "reject"
            }
        })
    }

    func testUdpRejectOfTcpOnlyBridgesStaysLast() {
        for options in [on, RussiaDirect.Options(sets: nil), RussiaDirect.Options(offReason: "user", sets: sets)] {
            let input = jsonObject(tcpOnlyBridges())
            let out = jsonObject(RussiaDirect.apply(jsonText(input), options).json)
            let route = routeRules(out)
            let reject = route.last ?? [:]
            XCTAssertEqual(reject["network"] as? String, "udp")
            XCTAssertEqual(reject["action"] as? String, "reject")
            XCTAssertEqual(route.filter { $0["network"] as? String == "udp" }.count, 1)
            // The torrent rule (and with Russia direct on, ours) come before it.
            XCTAssertTrue(route.dropLast().contains(where: isTorrent))
            if options.offReason == nil {
                XCTAssertTrue(route.dropLast().contains(where: isOurLogical))
            }
            // Everything else keeps its order.
            let others = routeRules(input).filter { $0["network"] as? String != "udp" }
            for i in others.indices where i < route.count {
                XCTAssertTrue(same(others[i], route[i]))
            }
        }
    }

    func testEverythingThroughVpnLeavesOnlyTheTorrentRule() {
        for name in ["mixed-fakedns-on", "mixed-fakedns-off", "mixed-proxy-mode", "tcp-bridges"] {
            let input = jsonObject(fixture(name))
            let (out, result) = apply(name, RussiaDirect.Options(offReason: "user", sets: sets))
            XCTAssertEqual(result.state, "off (user); torrents direct", name)
            XCTAssertFalse(result.applied, name)
            XCTAssertFalse(result.usesDnsRu, name)
            XCTAssertTrue(same(input["dns"], out["dns"]), name)
            let inRoute = routeRules(input)
            let outRoute = routeRules(out)
            XCTAssertEqual(outRoute.count, inRoute.count + 1, name)
            for i in inRoute.indices where i < outRoute.count {
                XCTAssertTrue(same(inRoute[i], outRoute[i]), name)
            }
            XCTAssertTrue(isTorrent(outRoute.last ?? [:]), name)
            XCTAssertNil((out["route"] as? [String: Any])?["rule_set"], name)
            XCTAssertFalse(result.json.contains("dns-ru"), name)
        }
    }

    func testHeadOffIsTheSameAsTheToggle() {
        let (out, result) = apply("mixed-fakedns-on", RussiaDirect.Options(offReason: "head", sets: sets))
        XCTAssertEqual(result.state, "off (head); torrents direct")
        XCTAssertTrue(isTorrent(routeRules(out).last ?? [:]))
        XCTAssertFalse(result.json.contains("dns-ru"))
    }

    func testWithoutRuleSetFilesRussianNamesGoBySuffixes() {
        for name in ["mixed-fakedns-on", "mixed-fakedns-off", "tcp-bridges"] {
            let input = jsonObject(fixture(name))
            let (out, result) = apply(name, RussiaDirect.Options(sets: nil))
            XCTAssertEqual(result.state, "on (suffixes)", name)
            XCTAssertTrue(result.applied, name)
            assertBlock(input, out, withSets: false)
        }
    }

    func testDnsRuFallbackResolvesThroughDnsDirect() {
        let input = jsonObject(fixture("mixed-fakedns-on"))
        let (out, result) = apply("mixed-fakedns-on", RussiaDirect.Options(sets: sets, dnsRuFallback: true))
        XCTAssertEqual(result.state, "on (dns-direct)")
        XCTAssertFalse(result.usesDnsRu)
        assertBlock(input, out, withSets: true, dnsServer: "dns-direct")
    }

    func testExtraExceptionsJoinTheBuiltInOnes() {
        let extra = ["blocked-one.ru", "jut.su", "blocked-two.su"]
        let input = jsonObject(fixture("mixed-fakedns-on"))
        let (out, _) = apply("mixed-fakedns-on", RussiaDirect.Options(sets: sets, extraExceptions: extra))
        assertBlock(input, out, withSets: true, extra: extra)
    }

    func testLegacyDnsFieldsKeepTheBlockOut() {
        let input = jsonObject(fixture("legacy-dns-strategy"))
        let (out, result) = apply("legacy-dns-strategy", on)
        XCTAssertTrue(result.state.hasPrefix("off (legacy: dns.rules[2].strategy)"), result.state)
        XCTAssertFalse(result.applied)
        XCTAssertTrue(same(input["dns"], out["dns"]))
        XCTAssertTrue(isTorrent(routeRules(out).last ?? [:]))
        XCTAssertEqual(routeRules(out).count, routeRules(input).count + 1)
    }

    func testEveryLegacyFieldIsSeen() {
        let base = jsonObject(fixture("mixed-fakedns-off"))
        // As JSON text, the way the app hands it over.
        func withRule(_ rule: [String: Any]) -> String {
            var root = base
            var section = dns(root)
            section["rules"] = (section["rules"] as? [Any] ?? []) + [rule]
            root["dns"] = section
            return jsonText(root)
        }
        let legacy: [[String: Any]] = [
            ["domain": ["a.example"], "server": "dns-direct", "strategy": "ipv4_only"],
            ["ip_cidr": ["10.0.0.0/8"], "server": "dns-direct"],
            ["ip_is_private": true, "server": "dns-direct"],
            ["ip_accept_any": true, "server": "dns-direct"],
            ["response_rcode": "NXDOMAIN", "server": "dns-direct"],
            ["rule_set": ["some-set"], "server": "dns-direct"],
            ["rule_set_ip_cidr_accept_empty": true, "server": "dns-direct"],
            ["type": "logical", "mode": "or", "server": "dns-direct",
             "rules": [["domain": ["a.example"]], ["ip_cidr": ["10.0.0.0/8"]]]],
        ]
        for rule in legacy {
            let text = withRule(rule)
            XCTAssertNotNil(RussiaDirect.legacyDnsReason(jsonObject(text)), jsonText(rule))
            XCTAssertFalse(RussiaDirect.apply(text, on).applied, jsonText(rule))
        }
        let fine: [[String: Any]] = [
            ["ip_cidr": ["10.0.0.0/8"], "match_response": true, "server": "dns-direct"],
            ["domain": ["a.example"], "server": "dns-direct", "strategy": "as_is"],
            ["ip_is_private": false, "server": "dns-direct"],
            ["ip_cidr": [String](), "server": "dns-direct"],
        ]
        for rule in fine {
            XCTAssertNil(RussiaDirect.legacyDnsReason(jsonObject(withRule(rule))), jsonText(rule))
        }
    }

    func testAForeignConfigIsLeftAlone() {
        let input = fixture("foreign-singbox")
        for options in [on, RussiaDirect.Options(offReason: "user", sets: sets), RussiaDirect.Options(sets: nil)] {
            let result = RussiaDirect.apply(input, options)
            XCTAssertEqual(result.json, input)
            XCTAssertFalse(result.applied)
            XCTAssertTrue(result.state.hasPrefix("off (not ours"), result.state)
        }
    }

    func testOurShapeIsRequired() {
        let base = jsonObject(fixture("mixed-fakedns-on"))
        func without(_ edit: (inout [String: Any]) -> Void) -> [String: Any] {
            var config = base
            edit(&config)
            return config
        }
        let broken: [[String: Any]] = [
            without { $0["outbounds"] = nil },
            without { root in
                root["outbounds"] = root.objects("outbounds").filter { outbound in outbound["tag"] as? String != "direct" }
            },
            without { root in
                var section = dns(root)
                section["servers"] = section.objects("servers").filter { server in server["tag"] as? String != "dns-direct" }
                root["dns"] = section
            },
            without { root in
                var section = dns(root)
                section["servers"] = (section["servers"] as? [Any] ?? []) + [["type": "udp", "tag": "dns-ru", "server": "192.0.2.1"]]
                root["dns"] = section
            },
            without { root in
                var route = root["route"] as? [String: Any] ?? [:]
                route["rule_set"] = [["tag": "geoip-ru", "type": "local", "format": "binary", "path": "/x"]]
                root["route"] = route
            },
            without { root in
                var route = root["route"] as? [String: Any] ?? [:]
                route["rules"] = (route["rules"] as? [Any] ?? []) + [["protocol": "bittorrent", "action": "reject"]]
                root["route"] = route
            },
            without { $0["route"] = nil },
        ]
        for config in broken {
            let text = jsonText(config)
            XCTAssertNotNil(RussiaDirect.notOursReason(jsonObject(text)))
            XCTAssertEqual(RussiaDirect.apply(text, on).json, text)
        }
    }

    func testApplyingTwiceChangesNothing() {
        for options in [on, RussiaDirect.Options(sets: nil), RussiaDirect.Options(sets: sets, dnsRuFallback: true), RussiaDirect.Options(offReason: "user")] {
            let once = RussiaDirect.apply(fixture("mixed-fakedns-on"), options).json
            let twice = RussiaDirect.apply(once, options)
            XCTAssertEqual(twice.json, once)
            XCTAssertFalse(twice.applied)
        }
    }

    func testNotJsonComesBackAsIs() {
        let text = "not a config"
        let result = RussiaDirect.apply(text, on)
        XCTAssertEqual(result.json, text)
        XCTAssertFalse(result.applied)
    }

    func testTheListsHoldTogether() {
        // Generated together with the files; a suffix fully covered by an exception would be dead.
        XCTAssertFalse(RussiaDirectLists.suffixes.isEmpty)
        XCTAssertFalse(RussiaDirectLists.exceptions.isEmpty)
        XCTAssertEqual(RussiaDirectLists.suffixes.count, Set(RussiaDirectLists.suffixes).count)
        XCTAssertEqual(RussiaDirectLists.exceptions.count, Set(RussiaDirectLists.exceptions).count)
        XCTAssertFalse(RussiaDirectLists.suffixes.contains(where: RussiaDirectLists.exceptions.contains))
        XCTAssertEqual(RussiaDirectLists.dnsRuType, "tcp")
        XCTAssertNotNil(RussiaDirectLists.dnsRuServer.range(of: #"^\d+\.\d+\.\d+\.\d+$"#, options: .regularExpression))
    }
}

/// The crash guard's mark carries the device's boot time: a mark from before a restart does not count.
final class RussiaDirectGuardMarkTests: XCTestCase {
    func testMarkCarriesTheBootTime() {
        let mark = RussiaDirectRuntime.mark("140:abc", bootedAt: 1_796_201_881)
        XCTAssertEqual(mark, "140:abc|1796201881")
        let read = RussiaDirectRuntime.readMark(mark)
        XCTAssertEqual(read.key, "140:abc")
        XCTAssertEqual(read.bootedAt, 1_796_201_881)
    }

    func testOlderMarkIsTheKeyAlone() {
        let read = RussiaDirectRuntime.readMark("140:abc")
        XCTAssertEqual(read.key, "140:abc")
        XCTAssertNil(read.bootedAt)
        XCTAssertEqual(RussiaDirectRuntime.mark("140:abc", bootedAt: nil), "140:abc")
    }

    func testRestartIsMoreThanAMinuteBetweenBoots() {
        XCTAssertFalse(RussiaDirectRuntime.deviceRestarted(since: 1_796_201_881, now: 1_796_201_884))
        XCTAssertTrue(RussiaDirectRuntime.deviceRestarted(since: 1_796_201_881, now: 1_796_202_881))
        XCTAssertFalse(RussiaDirectRuntime.deviceRestarted(since: 1_796_201_881, now: nil))
        XCTAssertNotNil(RussiaDirectRuntime.bootTime())
    }
}
