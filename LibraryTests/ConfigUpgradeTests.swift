@testable import Library
import Foundation
import XCTest

/// The one-time upgrade of saved configs. Port of ConfigUpgradeTest.kt: the
/// fixtures are Android's, as Apple's generator wrote them before the bridges
/// carried UDP (Fixtures.upgrade); upgraded, they must match what the current
/// generator writes for the same proxies, and an upgraded or new config must
/// need nothing more. Keys and hosts are made up.
///
/// The cache file and the unpinned stack reach saved configs at every start
/// (ExtensionProfile.prepareStartOptions), and the xray sidecar's log level when
/// the bridge starts (BridgeAuth.applyToXray), not through the upgrade: the
/// comparisons with the generator are made on what the core then gets.
final class ConfigUpgradeTests: XCTestCase {
    private var savedDns: SubscriptionDns!

    override func setUp() {
        super.setUp()
        savedDns = ProxyParser.lastDns
    }

    override func tearDown() {
        ProxyParser.lastDns = savedDns
        super.tearDown()
    }

    /// Android's ConfigUpgrade.NO_BRIDGE; Apple writes the same text inline.
    private let noBridge = "no bridge outbound its sidecars serve"

    private let noTrustTunnelStep =
        "PARITY: Apple's ConfigUpgrade has no TrustTunnel step (no tt sidecar; the TrustTunnel outbound keeps network tcp, no UDP resolve rule)"

    private let defaultDns = SubscriptionDns(remoteDns: "https://8.8.8.8/dns-query", directDns: "9.9.9.9")

    private struct Fixture {
        let proxies: () -> [ProxyConfig]
        let dns: SubscriptionDns
        var fakeDnsDiffers = false

        var hasTrustTunnel: Bool {
            proxies().contains { $0.ttUrl != nil }
        }
    }

    // The proxies of the fixtures, as the harness that wrote them defined them.
    private var fixtures: [(name: String, fixture: Fixture)] {
        [
            ("outline-only", Fixture(proxies: { [TestProxies.outline("OL 1")] }, dns: defaultDns)),
            // The old generators forgot dynamic keys when they turned FakeDNS off for
            // bridge-only profiles; the upgrade leaves FakeDNS as it is.
            ("outline-dynamic-only", Fixture(proxies: { [TestProxies.outlineDynamic("OLD 1")] }, dns: defaultDns, fakeDnsDiffers: true)),
            ("awg-only", Fixture(proxies: { [TestProxies.awg("AWG 1")] }, dns: defaultDns)),
            ("olcrtc-only", Fixture(proxies: { [TestProxies.olcrtc("OLC 1")] }, dns: defaultDns)),
            ("tt-only", Fixture(proxies: { [TestProxies.trustTunnel("TT 1")] }, dns: defaultDns)),
            ("xray-only", Fixture(proxies: { [TestProxies.xray("XH 1")] }, dns: defaultDns)),
            ("native-only", Fixture(proxies: { [TestProxies.native("SS 1")] }, dns: defaultDns)),
            ("xray-native", Fixture(proxies: { [TestProxies.xray("XH 2"), TestProxies.native("SS 2")] }, dns: defaultDns)),
            ("mixed", Fixture(proxies: {
                [TestProxies.native("SS 1"), TestProxies.outline("OL 2"), TestProxies.awg("AWG 2"), TestProxies.olcrtc("OLC 2"), TestProxies.trustTunnel("TT 2")]
            }, dns: defaultDns)),
            ("bridges-mixed", Fixture(proxies: {
                [TestProxies.outline("OL 3"), TestProxies.awg("AWG 3"), TestProxies.olcrtc("OLC 3"), TestProxies.trustTunnel("TT 3")]
            }, dns: defaultDns)),
            ("tt-olcrtc-udpdns", Fixture(proxies: { [TestProxies.trustTunnel("TT 4"), TestProxies.olcrtc("OLC 4")] },
                                         dns: SubscriptionDns(remoteDns: "udp://1.1.1.1", directDns: "9.9.9.9"))),
            ("outline-udpdns", Fixture(proxies: { [TestProxies.outline("OL 5"), TestProxies.outlineDynamic("OLD 5")] },
                                       dns: SubscriptionDns(remoteDns: "quic://dns.example.net", directDns: "9.9.9.9"),
                                       fakeDnsDiffers: true)),
        ]
    }

    private func fixture(_ name: String) throws -> Fixture {
        try XCTUnwrap(fixtures.first { $0.name == name }?.fixture, "fixture \(name)")
    }

    private func resource(_ path: String) -> String? {
        Fixtures.upgrade(path)
    }

    private func before(_ name: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        guard let text = resource("\(name).json") else {
            XCTFail("fixture \(name)", file: file, line: line)
            return ""
        }
        return text
    }

    /// Android's .tt.json sidecar has no place here: Apple's Sidecars has no TrustTunnel field.
    private func sidecarsOf(_ name: String) -> ConfigUpgrade.Sidecars {
        ConfigUpgrade.Sidecars(xray: resource("\(name).json.xray.json"), outline: resource("\(name).json.outline.json"),
                               wireproxy: resource("\(name).json.wg.json"), olcrtc: resource("\(name).json.olcrtc.json"))
    }

    private func sidecarsOf(_ result: GeneratedConfig) -> ConfigUpgrade.Sidecars {
        ConfigUpgrade.Sidecars(xray: result.xrayJSON, outline: result.outlineJSON, wireproxy: result.wireproxyJSON, olcrtc: result.olcrtcJSON)
    }

    private func sidecars(xray: String? = nil, outline: String? = nil, wireproxy: String? = nil, olcrtc: String? = nil) -> ConfigUpgrade.Sidecars {
        ConfigUpgrade.Sidecars(xray: xray, outline: outline, wireproxy: wireproxy, olcrtc: olcrtc)
    }

    private func generated(_ fixture: Fixture) throws -> GeneratedConfig {
        ProxyParser.lastDns = fixture.dns
        return try ConfigGenerator.generateFull(fixture.proxies())
    }

    /// The config as the core gets it at start (ExtensionProfile.prepareStartOptions).
    private func atStart(_ text: String) -> [String: Any] {
        jsonObject(ConfigTransforms.dropMixedStack(ConfigTransforms.ensureCacheFile(text)))
    }

    /// The xray sidecar as the bridge gets it (BridgeOrchestrator.start).
    private func xrayAtStart(_ text: String) -> [String: Any] {
        jsonObject(BridgeAuth.applyToXray(text))
    }

    /// FakeDNS and the DNS strategy out, as ConfigTransforms.stripFakeDns takes them out.
    private func withoutFakeDns(_ root: [String: Any]) -> [String: Any] {
        var root = root
        var section = dns(root)
        section["servers"] = section.objects("servers").filter { $0["tag"] as? String != "dns-fakeip" }
        section["rules"] = section.objects("rules").filter { $0["server"] as? String != "dns-fakeip" && $0["action"] as? String != "reject" }
        section["strategy"] = nil
        root["dns"] = section
        root["experimental"] = nil
        return root
    }

    func testUpgradedOldConfigsMatchTheNewGenerator() throws {
        for (name, fixture) in fixtures {
            let old = before(name)
            let result = ConfigUpgrade.upgrade(old, sidecarsOf(name))
            let upgraded = result.json ?? old
            let fresh = try generated(fixture)
            let expected = atStart(fresh.singbox)
            let actual = atStart(upgraded)
            let compare = {
                if fixture.fakeDnsDiffers {
                    XCTAssertEqual(canonical(self.withoutFakeDns(expected)), canonical(self.withoutFakeDns(actual)), name)
                } else {
                    XCTAssertEqual(canonical(expected), canonical(actual), name)
                }
            }
            if fixture.hasTrustTunnel {
                XCTExpectFailure(noTrustTunnelStep, failingBlock: compare)
            } else {
                compare()
            }
            // The xray sidecar too: the one the generator writes now.
            if let oldXray = resource("\(name).json.xray.json") {
                let freshXray = try XCTUnwrap(fresh.xrayJSON, name)
                XCTAssertEqual(canonical(xrayAtStart(freshXray)), canonical(xrayAtStart(result.xray ?? oldXray)), name)
            } else {
                XCTAssertNil(result.xray, name)
                XCTAssertNil(fresh.xrayJSON, name)
            }
        }
    }

    /// What a 5.4.0 release candidate wrote for xray-only: the 5.3.x shape, UDP refused last.
    private func xrayOnlyOfAReleaseCandidate() -> String {
        jsonText(editingRouteRules(jsonObject(before("xray-only"))) { $0.append(udpRejectRule) })
    }

    private func assertXrayBridge(_ outbound: [String: Any], _ port: Int, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(outbound["type"] as? String, "vless", file: file, line: line)
        XCTAssertEqual(outbound["server"] as? String, BridgePorts.socksHost, file: file, line: line)
        XCTAssertEqual(outbound["server_port"] as? Int, port, file: file, line: line)
        XCTAssertEqual(outbound["uuid"] as? String, BridgeAuth.uuidPlaceholder, file: file, line: line)
        XCTAssertEqual(outbound["packet_encoding"] as? String, "xudp", file: file, line: line)
        for key in ["network", "version", "username", "password", "udp_over_tcp"] {
            XCTAssertNil(outbound[key], key, file: file, line: line)
        }
    }

    private func assertVlessSidecar(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let root = jsonObject(text)
        let inbounds = root.objects("inbounds")
        XCTAssertFalse(inbounds.isEmpty, file: file, line: line)
        for inbound in inbounds {
            XCTAssertEqual(inbound["protocol"] as? String, "vless", file: file, line: line)
            XCTAssertTrue((inbound["tag"] as? String ?? "").hasPrefix("vless-in-"), file: file, line: line)
            XCTAssertEqual(inbound["listen"] as? String, BridgePorts.socksHost, file: file, line: line)
            let settings = inbound["settings"] as? [String: Any] ?? [:]
            XCTAssertEqual(settings["decryption"] as? String, "none", file: file, line: line)
            XCTAssertEqual(settings.objects("clients").first?["id"] as? String, BridgeAuth.uuidPlaceholder, file: file, line: line)
            XCTAssertNil(settings["udp"], file: file, line: line)
            XCTAssertNil(settings["auth"], file: file, line: line)
        }
        let routed = (root["routing"] as? [String: Any] ?? [:]).objects("rules").map { strings($0["inboundTag"])?.first ?? "" }
        XCTAssertEqual(inbounds.map { $0["tag"] as? String ?? "" }, routed, file: file, line: line)
    }

    func testXrayBecomesVlessWithUdpAndItsSidecarFollows() throws {
        for (name, tag) in [("xray-only", "XH 1"), ("xray-native", "XH 2")] {
            let result = ConfigUpgrade.upgrade(before(name), sidecarsOf(name))
            let config = jsonObject(result.json)
            assertXrayBridge(outbound(config, tag), BridgePorts.base)
            // UDP goes to the bridge: nothing refused.
            XCTAssertTrue(udpRules(config).isEmpty, "\(name) udp rules: \(udpRules(config))")
            XCTAssertEqual(actions(routeRules(config)), ["sniff", "hijack-dns"])
            // DoH already, TCP: stays.
            XCTAssertEqual(dnsServer(config, "dns-remote")["type"] as? String, "https")
            assertVlessSidecar(try XCTUnwrap(result.xray))
            XCTAssertTrue(result.changes.contains { $0.contains("VLESS to the xray bridge") }, "\(result.changes)")
            XCTAssertTrue(result.changes.contains { $0.contains("xray bridge: VLESS inbounds") }, "\(result.changes)")
            // No keys in the log lines.
            XCTAssertFalse(result.changes.contains { $0.contains(BridgeAuth.uuidPlaceholder) })
        }
        // A UDP DNS server is asked over TCP through the bridge, as through the others.
        let udpDns = editingDnsServer(jsonObject(before("xray-only")), "dns-remote") {
            $0["type"] = "udp"
            $0["server"] = "1.1.1.1"
        }
        let config = jsonObject(ConfigUpgrade.upgrade(jsonText(udpDns), sidecarsOf("xray-only")).json)
        XCTAssertEqual(dnsServer(config, "dns-remote")["type"] as? String, "tcp")
    }

    func testTheRefusalOfAReleaseCandidateGoesOnceXrayCarriesUdp() throws {
        let result = ConfigUpgrade.upgrade(xrayOnlyOfAReleaseCandidate(), sidecarsOf("xray-only"))
        let json = try XCTUnwrap(result.json)
        XCTAssertTrue(udpRules(jsonObject(json)).isEmpty)
        XCTExpectFailure("PARITY: Apple logs \"UDP refusal and its NTP rule removed (a proxy carries UDP)\", Android \"UDP refusal removed (a proxy carries UDP)\"") {
            XCTAssertTrue(result.changes.contains { $0.contains("UDP refusal removed") }, "\(result.changes)")
        }
        ProxyParser.lastDns = defaultDns
        XCTAssertEqual(canonical(atStart(try generated(fixture("xray-only")).singbox)), canonical(atStart(json)))
        // xray with olcRTC: xray carries UDP, so nothing is refused either.
        let xrayOlcrtc = try ConfigGenerator.generateFull([TestProxies.xray("XH 7"), TestProxies.olcrtc("OLC 7")])
        XCTAssertTrue(udpRules(jsonObject(xrayOlcrtc.singbox)).isEmpty)
    }

    func testAPairLeftHalfDoneIsCompleted() throws {
        let full = ConfigUpgrade.upgrade(before("xray-only"), sidecarsOf("xray-only"))
        let fullJson = try XCTUnwrap(full.json)
        let fullXray = try XCTUnwrap(full.xray)
        // The sidecar written, the config not.
        let configOnly = ConfigUpgrade.upgrade(before("xray-only"), sidecars(xray: fullXray))
        XCTAssertNil(configOnly.xray)
        XCTAssertEqual(canonical(jsonObject(fullJson)), canonical(jsonObject(configOnly.json)))
        // The config written, the sidecar not.
        let sidecarOnly = ConfigUpgrade.upgrade(fullJson, sidecarsOf("xray-only"))
        XCTAssertNil(sidecarOnly.json)
        XCTAssertNil(sidecarOnly.skipped)
        XCTAssertEqual(sidecarOnly.xray, fullXray)
        XCTAssertEqual(sidecarOnly.changes, ["xray bridge: VLESS inbounds"])
        // Both written: nothing more.
        let done = ConfigUpgrade.upgrade(fullJson, sidecars(xray: fullXray))
        XCTAssertNil(done.json)
        XCTAssertNil(done.xray)
        XCTAssertTrue(done.changes.isEmpty)
    }

    func testAnXraySidecarIsUpgradedOnlyWithAConfigThatReachesIt() throws {
        // No xray outbound in the config: the sidecar is not touched (and the
        // outline outbound is not taken for xray).
        let outline = ConfigUpgrade.upgrade(before("outline-only"),
                                            sidecars(xray: resource("xray-only.json.xray.json"), outline: resource("outline-only.json.outline.json")))
        XCTAssertNil(outline.xray)
        XCTAssertEqual(outbound(jsonObject(outline.json), "OL 1")["type"] as? String, "socks")
        // A port the xray sidecar does not serve: the socks outbound is no xray bridge.
        let elsewhere = editingOutbound(jsonObject(before("xray-only")), "XH 1") { $0["server_port"] = BridgePorts.base + 5 }
        let result = ConfigUpgrade.upgrade(jsonText(elsewhere), sidecarsOf("xray-only"))
        XCTAssertNil(result.json)
        XCTAssertNil(result.xray)
        XCTAssertEqual(result.skipped, noBridge)
        // An xray sidecar whose inbound is neither SOCKS5 nor VLESS: no bridge either.
        var odd = jsonObject(resource("xray-only.json.xray.json"))
        odd["inbounds"] = odd.objects("inbounds").map { inbound -> [String: Any] in
            var inbound = inbound
            if inbound["protocol"] as? String == "socks" { inbound["protocol"] = "http" }
            return inbound
        }
        XCTAssertEqual(ConfigUpgrade.upgrade(before("xray-only"), sidecars(xray: jsonText(odd))).skipped, noBridge)
    }

    func testTheXraySidecarUpgradeKeepsEverythingElse() throws {
        let oldText = try XCTUnwrap(resource("xray-only.json.xray.json"))
        let old = jsonObject(oldText)
        let new = jsonObject(ConfigUpgrade.upgradeXraySidecar(oldText))
        XCTAssertEqual(canonical(old["outbounds"]), canonical(new["outbounds"]))
        XCTAssertEqual(canonical(old["log"]), canonical(new["log"]))
        let oldInbound = old.objects("inbounds").first ?? [:]
        let newInbound = new.objects("inbounds").first ?? [:]
        for key in ["listen", "port", "sniffing"] {
            XCTAssertEqual(canonical(oldInbound[key]), canonical(newInbound[key]), key)
        }
        // An inboundTag given as a plain string is renamed too; a tag that is
        // not the old generator's stays, with its rule.
        var custom = old
        var routing = custom["routing"] as? [String: Any] ?? [:]
        var rules = routing.objects("rules")
        rules[0]["inboundTag"] = "socks-in-0"
        routing["rules"] = rules
        custom["routing"] = routing
        let renamed = jsonObject(ConfigUpgrade.upgradeXraySidecar(jsonText(custom)))
        XCTAssertEqual((renamed["routing"] as? [String: Any] ?? [:]).objects("rules").first?["inboundTag"] as? String, "vless-in-0")
        let mine = jsonObject(oldText.replacingOccurrences(of: "socks-in-0", with: "mine"))
        let kept = jsonObject(ConfigUpgrade.upgradeXraySidecar(jsonText(mine)))
        XCTAssertEqual(kept.objects("inbounds").first?["tag"] as? String, "mine")
        XCTAssertEqual(strings((kept["routing"] as? [String: Any] ?? [:]).objects("rules").first?["inboundTag"])?.first, "mine")
        // Nothing to do, or not an xray config: nil.
        XCTAssertNil(ConfigUpgrade.upgradeXraySidecar(jsonText(new)))
        for text: String? in [nil, "", "{", "[]", "{\"inbounds\": 7}"] {
            XCTAssertNil(ConfigUpgrade.upgradeXraySidecar(text), text ?? "nil")
        }
    }

    func testWhatTheUpgradeChanges() throws {
        // Outline only: UDP through the bridge, no UDP rule, DNS through the tunnel.
        let outline = jsonObject(ConfigUpgrade.upgrade(before("outline-only"), sidecarsOf("outline-only")).json)
        let ol = outbound(outline, "OL 1")
        XCTAssertNil(ol["network"])
        let uot = ol["udp_over_tcp"] as? [String: Any]
        XCTAssertEqual(uot?["version"] as? Int, 2)
        XCTAssertEqual(uot?["enabled"] as? Bool, true)
        XCTAssertTrue(udpRules(outline).isEmpty)
        XCTAssertEqual(dnsServer(outline, "dns-remote")["detour"] as? String, "select")

        // AmneziaWG keeps its IPv4-only resolution and gets UDP too.
        let awg = outbound(jsonObject(ConfigUpgrade.upgrade(before("awg-only"), sidecarsOf("awg-only")).json), "AWG 1")
        XCTAssertNil(awg["network"])
        XCTAssertEqual(awg["domain_strategy"] as? String, "ipv4_only")

        // olcRTC + TrustTunnel with UDP DNS: TrustTunnel carries plain UDP, so nothing is
        // refused; DNS over TCP through the tunnel; olcRTC stays TCP-only.
        let ttOlc = ConfigUpgrade.upgrade(before("tt-olcrtc-udpdns"), sidecarsOf("tt-olcrtc-udpdns"))
        let config = jsonObject(ttOlc.json)
        XCTExpectFailure(noTrustTunnelStep) {
            XCTAssertEqual(actions(routeRules(config)), ["sniff", "hijack-dns"])
        }
        XCTExpectFailure(noTrustTunnelStep) {
            XCTAssertTrue(udpRules(config).isEmpty, "tt-olcrtc udp rules: \(udpRules(config))")
        }
        XCTAssertEqual(dnsServer(config, "dns-remote")["type"] as? String, "tcp")
        XCTAssertEqual(dnsServer(config, "dns-remote")["detour"] as? String, "select")
        XCTExpectFailure(noTrustTunnelStep) {
            XCTAssertNil(outbound(config, "TT 4")["network"], "TT 4: \(outbound(config, "TT 4"))")
        }
        XCTAssertNil(outbound(config, "TT 4")["udp_over_tcp"])
        XCTAssertEqual(outbound(config, "OLC 4")["network"] as? String, "tcp")
        XCTAssertTrue(ttOlc.changes.contains { $0.contains("udp → direct") }, "\(ttOlc.changes)")
        XCTExpectFailure(noTrustTunnelStep) {
            XCTAssertTrue(ttOlc.changes.contains { $0.contains("TrustTunnel's relay") }, "changes: \(ttOlc.changes)")
        }

        // olcRTC only: no proxy carries UDP, so UDP is refused, last.
        let olc = jsonObject(ConfigUpgrade.upgrade(before("olcrtc-only"), sidecarsOf("olcrtc-only")).json)
        XCTAssertTrue(same(routeRules(olc).last, udpRejectRule))

        // xray only: VLESS to the bridge, which carries UDP now; nothing refused.
        let xray = jsonObject(ConfigUpgrade.upgrade(before("xray-only"), sidecarsOf("xray-only")).json)
        XCTAssertTrue(udpRules(xray).isEmpty)
        XCTAssertEqual(outbound(xray, "XH 1")["type"] as? String, "vless")
        XCTAssertNil(outbound(xray, "XH 1")["network"])
        XCTAssertEqual(dnsServer(xray, "dns-remote")["type"] as? String, "https")

        // Mixed with a native proxy: nothing refused, bridges carry UDP where they can.
        let mixed = jsonObject(ConfigUpgrade.upgrade(before("mixed"), sidecarsOf("mixed")).json)
        XCTAssertFalse(udpRules(mixed).contains { $0["action"] as? String == "reject" }, "mixed udp rules: \(udpRules(mixed))")
        XCTAssertNil(outbound(mixed, "OL 2")["network"])
        XCTAssertNil(outbound(mixed, "AWG 2")["network"])
        XCTAssertEqual(outbound(mixed, "OLC 2")["network"] as? String, "tcp")
        XCTExpectFailure(noTrustTunnelStep) {
            XCTAssertNil(outbound(mixed, "TT 2")["network"], "TT 2: \(outbound(mixed, "TT 2"))")
        }
        // FakeDNS stays.
        XCTAssertNotNil(mixed["experimental"])
        // With FakeDNS and TrustTunnel, UDP names are resolved on the route right after hijack-dns:
        // the TrustTunnel relay takes addresses only.
        if dnsServers(mixed).contains(where: { $0["type"] as? String == "fakeip" }) {
            let rules = routeRules(mixed)
            XCTExpectFailure(noTrustTunnelStep) {
                XCTAssertEqual(actions(Array(rules.prefix(3))), ["sniff", "hijack-dns", "resolve"])
            }
            XCTExpectFailure(noTrustTunnelStep) {
                XCTAssertTrue(rules.count > 2 && same(rules[2], ConfigGenerator.udpResolveRule))
            }
        }
    }

    func testAnUpgradedConfigNeedsNothingMore() {
        for (name, _) in fixtures {
            let first = ConfigUpgrade.upgrade(before(name), sidecarsOf(name))
            guard let once = first.json else { continue }
            var set = sidecarsOf(name)
            set.xray = first.xray ?? set.xray
            let twice = ConfigUpgrade.upgrade(once, set)
            XCTAssertNil(twice.json, name)
            XCTAssertNil(twice.xray, name)
            XCTAssertTrue(twice.changes.isEmpty, name)
            XCTAssertNil(twice.skipped, name)
        }
    }

    func testANewConfigNeedsNoUpgrade() throws {
        for (name, fixture) in fixtures {
            let result = try generated(fixture)
            let upgrade = ConfigUpgrade.upgrade(result.singbox, sidecarsOf(result))
            XCTAssertNil(upgrade.json, name)
            XCTAssertNil(upgrade.xray, name)
            XCTAssertTrue(upgrade.changes.isEmpty, name)
        }
    }

    func testConfigsWithoutBridgesAreLeftAlone() {
        let result = ConfigUpgrade.upgrade(before("native-only"), sidecarsOf("native-only"))
        XCTAssertNil(result.json)
        XCTAssertEqual(result.skipped, noBridge)
    }

    /// A sing-box config in our frame (Hiddify uses the same tags), with the old UDP rule.
    private func lookalike() -> String {
        // Not generated by us: a user's own local SOCKS proxy on the bridge host.
        jsonText(editingOutbound(jsonObject(before("olcrtc-only")), "OLC 1") { $0["server_port"] = 1080 })
    }

    func testForeignConfigsAreLeftAlone() throws {
        let foreign = try XCTUnwrap(Fixtures.text("russia-direct/foreign-singbox.json"))
        for set in [sidecars(), sidecarsOf("mixed")] {
            let result = ConfigUpgrade.upgrade(foreign, set)
            XCTAssertNil(result.json)
            XCTAssertTrue(result.skipped?.hasPrefix("not ours") == true, result.skipped ?? "nil")
        }
        // Our frame and a socks outbound to the bridge host, but no sidecar
        // serves its port: left alone, the user's UDP rule stays.
        for set in [sidecars(), sidecarsOf("olcrtc-only"), sidecarsOf("mixed")] {
            let result = ConfigUpgrade.upgrade(lookalike(), set)
            XCTAssertNil(result.json)
            XCTAssertEqual(result.skipped, noBridge)
        }
        // The same with a sidecar that serves the port: ours, upgraded.
        let served = sidecars(olcrtc: #"{"endpoints":[{"url":"olcrtc://example","port":1080}]}"#)
        XCTAssertNotNil(ConfigUpgrade.upgrade(lookalike(), served).json)
    }

    func testABridgeCountsAsOutlineOrAwgOnlyByItsOwnSidecar() {
        // The Outline port listed by the olcRTC sidecar instead (a broken
        // profile): it is not taken for Outline, so it stays TCP only.
        let config = jsonObject(ConfigUpgrade.upgrade(before("outline-only"), sidecars(olcrtc: resource("outline-only.json.outline.json"))).json)
        XCTAssertEqual(outbound(config, "OL 1")["network"] as? String, "tcp")
        XCTAssertNil(outbound(config, "OL 1")["udp_over_tcp"])
        // Nothing carries UDP then: refused, not sent direct.
        XCTAssertTrue(same(routeRules(config).last, udpRejectRule))
        XCTAssertFalse(udpRules(config).contains { $0["outbound"] != nil })
    }

    func testBrokenInputNeverThrows() {
        for text in ["", "{", "[]", "null", "42", "{\"outbounds\": 5}", "{\"outbounds\": []}"] {
            let result = ConfigUpgrade.upgrade(text, sidecarsOf("outline-only"))
            XCTAssertNil(result.json, text)
            XCTAssertNotNil(result.skipped, text)
        }
        // Our frame, but dns-remote is not an object.
        var odd = jsonObject(before("outline-only"))
        var section = dns(odd)
        var servers = section["servers"] as? [Any] ?? []
        if !servers.isEmpty { servers[0] = "dns-remote" }
        section["servers"] = servers
        odd["dns"] = section
        XCTAssertNil(ConfigUpgrade.upgrade(jsonText(odd), sidecarsOf("outline-only")).json)
        // Sidecars that are not JSON count as none (Android's tt "null" has no place here).
        let garbage = sidecars(xray: "{\"inbounds\": 7}", outline: "{oops", wireproxy: "", olcrtc: "[]")
        let result = ConfigUpgrade.upgrade(before("outline-only"), garbage)
        XCTAssertNil(result.json)
        XCTAssertEqual(result.skipped, noBridge)
    }

    func testRussiaDirectKeepsTheRefusalLastAfterTheUpgrade() throws {
        let sets = RussiaDirect.Sets(geosite: "/data/geosite-category-ru.srs", geoip: "/data/geoip-ru.srs")
        for name in ["olcrtc-only"] {
            let upgraded = try XCTUnwrap(ConfigUpgrade.upgrade(before(name), sidecarsOf(name)).json)
            for options in [RussiaDirect.Options(sets: sets), RussiaDirect.Options(offReason: "user", sets: sets)] {
                let out = jsonObject(RussiaDirect.apply(upgraded, options).json)
                let rules = routeRules(out)
                XCTAssertTrue(same(rules.last, udpRejectRule), name)
                XCTAssertEqual(udpRules(out).count, 1, name)
                XCTAssertTrue(rules.count > 3, name)
            }
        }
        // xray only carries UDP now: Russia direct adds its rules, nothing refuses UDP.
        let xray = try XCTUnwrap(ConfigUpgrade.upgrade(before("xray-only"), sidecarsOf("xray-only")).json)
        for options in [RussiaDirect.Options(sets: sets), RussiaDirect.Options(offReason: "user", sets: sets)] {
            let out = jsonObject(RussiaDirect.apply(xray, options).json)
            XCTAssertFalse(routeRules(out).contains(where: isUdpReject))
            XCTAssertTrue(routeRules(out).count > 2)
        }
    }

    func testARefusalThatIsNotLastMovesLast() throws {
        let upgraded = jsonObject(ConfigUpgrade.upgrade(before("olcrtc-only"), sidecarsOf("olcrtc-only")).json)
        let edited = editingRouteRules(upgraded) { $0.append(["ip_is_private": true, "outbound": "direct"]) }
        let result = ConfigUpgrade.upgrade(jsonText(edited), sidecarsOf("olcrtc-only"))
        let config = jsonObject(result.json)
        XCTAssertTrue(same(routeRules(config).last, udpRejectRule))
        XCTAssertEqual(udpRules(config).count, 1)
        XCTAssertTrue(result.changes.contains { $0.contains("moved last") }, "\(result.changes)")
    }

    func testNtpGoesDirectJustAheadOfTheRefusal() {
        let config = jsonObject(ConfigUpgrade.upgrade(before("olcrtc-only"), sidecarsOf("olcrtc-only")).json)
        let rules = routeRules(config)
        XCTAssertTrue(same(rules.last, udpRejectRule))
        XCTAssertTrue(rules.count >= 2 && isNtp(rules[rules.count - 2]))
        XCTAssertEqual(rules.filter(isNtp).count, 1)
    }

    func testTheNtpRuleGoesWithTheRefusalWhereAProxyCarriesUdp() {
        // A config whose proxies carry UDP, with both rules left over.
        let upgraded = jsonObject(ConfigUpgrade.upgrade(before("xray-only"), sidecarsOf("xray-only")).json)
        let edited = editingRouteRules(upgraded) { $0.append(contentsOf: [ntpDirectRule, udpRejectRule]) }
        let result = ConfigUpgrade.upgrade(jsonText(edited), sidecarsOf("xray-only"))
        let rules = routeRules(jsonObject(result.json))
        XCTAssertFalse(rules.contains { isNtp($0) || isUdpReject($0) })
        XCTAssertTrue(result.changes.contains { $0.contains("NTP rule removed") }, "\(result.changes)")
    }
}
