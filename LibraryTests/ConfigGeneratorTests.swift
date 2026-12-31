@testable import Library
import Foundation
import XCTest

/// UDP of the bridges in the generated sing-box config: Outline and AmneziaWG
/// carry it inside the TCP connection to the bridge (udp_over_tcp), xray inside
/// its VLESS connection (XUDP), TrustTunnel by plain UDP ASSOCIATE, olcRTC
/// carries TCP only, and no profile sends UDP or DNS around the tunnel any
/// more. Port of ConfigGeneratorTest.kt. On Apple the bridges listen on
/// 127.0.0.1 from port 42890 (BridgePorts) and their outbounds carry no
/// bind_interface; keys and hosts below are made up.
final class ConfigGeneratorTests: XCTestCase {
    private var savedDns: SubscriptionDns!

    override func setUp() {
        super.setUp()
        savedDns = ProxyParser.lastDns
    }

    override func tearDown() {
        ProxyParser.lastDns = savedDns
        super.tearDown()
    }

    private func generate(_ proxies: ProxyConfig...) throws -> [String: Any] {
        try generate(proxies)
    }

    private func generate(_ proxies: [ProxyConfig]) throws -> [String: Any] {
        jsonObject(try ConfigGenerator.generateFull(proxies).singbox)
    }

    private func assertCarriesUdp(_ outbound: [String: Any], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(outbound["type"] as? String, "socks", file: file, line: line)
        XCTAssertEqual(outbound["server"] as? String, BridgePorts.socksHost, file: file, line: line)
        XCTAssertNil(outbound["network"], "no network limit", file: file, line: line)
        let uot = outbound["udp_over_tcp"] as? [String: Any]
        XCTAssertEqual(uot?["enabled"] as? Bool, true, file: file, line: line)
        XCTAssertEqual(uot?["version"] as? Int, 2, file: file, line: line)
    }

    private func assertTcpOnly(_ outbound: [String: Any], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(outbound["type"] as? String, "socks", file: file, line: line)
        XCTAssertEqual(outbound["network"] as? String, "tcp", file: file, line: line)
        XCTAssertNil(outbound["udp_over_tcp"], file: file, line: line)
    }

    /// xray: VLESS without TLS to the bridge on the loopback, UDP as XUDP, the
    /// UUID a placeholder BridgeAuth replaces at start. Nothing of a socks
    /// outbound left, which sing-box would refuse as unknown fields.
    private func assertXrayBridge(_ outbound: [String: Any], _ port: Int, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(outbound["type"] as? String, "vless", file: file, line: line)
        XCTAssertEqual(outbound["server"] as? String, BridgePorts.socksHost, file: file, line: line)
        XCTAssertEqual(outbound["server_port"] as? Int, port, file: file, line: line)
        XCTAssertEqual(outbound["uuid"] as? String, BridgeAuth.uuidPlaceholder, file: file, line: line)
        XCTAssertEqual(outbound["packet_encoding"] as? String, "xudp", file: file, line: line)
        XCTAssertNil(outbound["network"], "no network limit", file: file, line: line)
        for key in ["flow", "tls", "transport", "multiplex", "version", "username", "password", "udp_over_tcp", "domain_strategy"] {
            XCTAssertNil(outbound[key], key, file: file, line: line)
        }
        XCTAssertTrue(ConfigGenerator.carriesUdp(outbound), file: file, line: line)
    }

    /// TrustTunnel: UDP by plain SOCKS5 UDP ASSOCIATE — the library does not speak UDP over TCP.
    private func assertCarriesPlainUdp(_ outbound: [String: Any], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(outbound["type"] as? String, "socks", file: file, line: line)
        XCTAssertEqual(outbound["server"] as? String, BridgePorts.socksHost, file: file, line: line)
        XCTAssertEqual(outbound["version"] as? String, "5", file: file, line: line)
        XCTAssertNil(outbound["network"], "no network limit", file: file, line: line)
        XCTAssertNil(outbound["udp_over_tcp"], "no udp_over_tcp", file: file, line: line)
    }

    /// Nothing sends UDP around the tunnel, and DNS goes through it.
    private func assertNoLeak(_ config: [String: Any], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(udpRules(config).contains { $0["outbound"] as? String == "direct" }, file: file, line: line)
        XCTAssertEqual(dnsServer(config, "dns-remote")["detour"] as? String, "select", file: file, line: line)
        XCTAssertEqual((config["route"] as? [String: Any])?["final"] as? String, "select", file: file, line: line)
    }

    /// Android writes no "experimental" without FakeDNS.
    private func assertNoExperimental(_ config: [String: Any], file: StaticString = #filePath, line: UInt = #line) {
        XCTExpectFailure("PARITY: Apple writes experimental.cache_file into every config (the select pick survives a reconnect); Android only with FakeDNS") {
            XCTAssertNil(config["experimental"], file: file, line: line)
        }
        // The FakeDNS half of it holds.
        XCTAssertNil(cacheFile(config)?["store_fakeip"], file: file, line: line)
    }

    func testOutlineOnlyCarriesUdpThroughTheBridge() throws {
        ProxyParser.lastDns = SubscriptionDns(remoteDns: "udp://8.8.8.8", directDns: "9.9.9.9")
        let config = try generate(TestProxies.outline())
        assertCarriesUdp(outbound(config, "OL"))
        XCTAssertTrue(udpRules(config).isEmpty)
        assertNoLeak(config)
        // DNS through a bridge goes over its TCP path.
        XCTAssertEqual(dnsServer(config, "dns-remote")["type"] as? String, "tcp")
        // FakeDNS and the IPv4-only strategy stay as they were for bridge-only profiles.
        assertNoExperimental(config)
        XCTAssertEqual(dns(config)["strategy"] as? String, "ipv4_only")
    }

    func testOutlineDynamicKeyCarriesUdpToo() throws {
        let config = try generate(TestProxies.outlineDynamic())
        assertCarriesUdp(outbound(config, "OLD"))
        assertNoLeak(config)
        XCTAssertTrue(udpRules(config).isEmpty)
        // A dynamic key is an Outline bridge: no FakeDNS, IPv4 only, as for a plain key.
        assertNoExperimental(config)
        XCTAssertFalse(dnsServers(config).contains { $0["type"] as? String == "fakeip" })
        XCTAssertEqual(dns(config)["strategy"] as? String, "ipv4_only")
    }

    func testOutlineKeysPlainAndDynamicAreBridgeOnly() throws {
        let config = try generate(TestProxies.outline(), TestProxies.outlineDynamic())
        assertNoExperimental(config)
        XCTAssertEqual(dns(config)["strategy"] as? String, "ipv4_only")
    }

    func testAwgOnlyCarriesUdpThroughTheBridge() throws {
        let config = try generate(TestProxies.awg())
        let awg = outbound(config, "AWG")
        assertCarriesUdp(awg)
        XCTAssertEqual(awg["domain_strategy"] as? String, "ipv4_only")
        XCTAssertTrue(udpRules(config).isEmpty)
        assertNoLeak(config)
        assertNoExperimental(config)
    }

    func testOlcrtcOnlyRefusesUdpAndAsksDnsOverTcp() throws {
        ProxyParser.lastDns = SubscriptionDns(remoteDns: "1.1.1.1", directDns: "9.9.9.9")
        let config = try generate(TestProxies.olcrtc())
        assertTcpOnly(outbound(config, "OLC"))
        let rules = routeRules(config)
        let udp = udpRules(config)
        XCTAssertEqual(udp.count, 1)
        let reject = udp.first ?? [:]
        XCTAssertEqual(reject["action"] as? String, "reject")
        XCTAssertNil(reject["outbound"])
        // Right after the sniff / hijack-dns prelude, so DNS is hijacked first;
        // only NTP goes ahead of it, direct.
        XCTAssertEqual(actions(rules), ["sniff", "hijack-dns", "route", "reject"])
        XCTAssertTrue(rules.count > 2 && isNtp(rules[2]))
        assertNoLeak(config)
        let remote = dnsServer(config, "dns-remote")
        XCTAssertEqual(remote["type"] as? String, "tcp")
        XCTAssertEqual(remote["server"] as? String, "1.1.1.1")
        // dns-direct (outside the tunnel, for proxy hostnames) is left alone.
        XCTAssertEqual(dnsServer(config, "dns-direct")["type"] as? String, "udp")
    }

    func testTrustTunnelOnlyCarriesUdpByPlainAssociate() throws {
        ProxyParser.lastDns = SubscriptionDns(remoteDns: "udp://8.8.8.8", directDns: "9.9.9.9")
        let config = try generate(TestProxies.trustTunnel())
        let tt = outbound(config, "TT")
        assertCarriesPlainUdp(tt)
        XCTAssertEqual(tt["server_port"] as? Int, BridgePorts.base + BridgePorts.trusttunnelOffset)
        // No refusal: UDP goes to the bridge.
        XCTAssertTrue(udpRules(config).isEmpty)
        XCTAssertEqual(actions(routeRules(config)), ["sniff", "hijack-dns"])
        assertNoLeak(config)
        // DNS through the bridge still goes over its TCP path.
        XCTAssertEqual(dnsServer(config, "dns-remote")["type"] as? String, "tcp")
        // No FakeDNS for a profile made only of bridges: its UDP destinations
        // are addresses, the only kind the TrustTunnel relay takes.
        assertNoExperimental(config)
        XCTAssertFalse(dnsServers(config).contains { $0["type"] as? String == "fakeip" })
        XCTAssertEqual(dns(config)["strategy"] as? String, "ipv4_only")
    }

    func testTrustTunnelLiftsTheRejectOfOlcrtc() throws {
        let config = try generate(TestProxies.trustTunnel(), TestProxies.olcrtc())
        assertCarriesPlainUdp(outbound(config, "TT"))
        assertTcpOnly(outbound(config, "OLC"))
        XCTAssertTrue(udpRules(config).isEmpty)
        assertNoLeak(config)
        // The default remote DNS is DoH, TCP already.
        XCTAssertEqual(dnsServer(config, "dns-remote")["type"] as? String, "https")
    }

    func testBridgesThatCarryUdpLiftTheReject() throws {
        ProxyParser.lastDns = SubscriptionDns(remoteDns: "udp://8.8.8.8", directDns: "9.9.9.9")
        let config = try generate(TestProxies.outline(), TestProxies.olcrtc(), TestProxies.trustTunnel())
        assertCarriesUdp(outbound(config, "OL"))
        assertTcpOnly(outbound(config, "OLC"))
        assertCarriesPlainUdp(outbound(config, "TT"))
        XCTAssertTrue(udpRules(config).isEmpty)
        assertNoLeak(config)
        // A TCP-only bridge can still be picked by hand: DNS over TCP.
        XCTAssertEqual(dnsServer(config, "dns-remote")["type"] as? String, "tcp")
    }

    func testMixedProfileKeepsFakeDnsAndCarriesUdp() throws {
        let config = try generate(TestProxies.native(), TestProxies.outline(), TestProxies.awg(), TestProxies.olcrtc(), TestProxies.trustTunnel())
        assertCarriesUdp(outbound(config, "OL"))
        assertCarriesUdp(outbound(config, "AWG"))
        assertTcpOnly(outbound(config, "OLC"))
        assertCarriesPlainUdp(outbound(config, "TT"))
        XCTAssertEqual(outbound(config, "SS")["type"] as? String, "shadowsocks")
        XCTAssertNil(outbound(config, "SS")["udp_over_tcp"])
        // Nothing refused, and no rule for the UDP of every server.
        XCTAssertTrue(udpRules(config).isEmpty)
        assertNoLeak(config)
        XCTAssertEqual(cacheFile(config)?["store_fakeip"] as? Bool, true)
        XCTAssertNil(dns(config)["strategy"])
    }

    /// Its relay takes addresses only; a UDP flow to a fake address would reach it with the name.
    func testNamesOfUdpFlowsAreResolvedForTrustTunnelThroughTheTunnel() throws {
        let config = try generate(TestProxies.native(), TestProxies.trustTunnel())
        assertCarriesPlainUdp(outbound(config, "TT"))
        // FakeDNS is on: a native outbound is in the profile.
        XCTAssertEqual(cacheFile(config)?["store_fakeip"] as? Bool, true)
        let resolver = outbound(config, "TT")["udp_domain_resolver"] as? [String: String]
        XCTAssertEqual(resolver, ["server": "dns-remote", "strategy": "prefer_ipv4"])
        // dns-remote goes through the tunnel.
        XCTAssertEqual(dnsServer(config, "dns-remote")["detour"] as? String, "select")
        XCTAssertEqual(actions(routeRules(config)), ["sniff", "hijack-dns"])
        assertNoLeak(config)
    }

    /// Every other server gets the name and goes to the site by the address it takes for TCP too.
    func testOtherServersGetTheNamesOfUdpFlows() throws {
        let profiles: [[ProxyConfig]] = [
            [TestProxies.trustTunnel()],
            [TestProxies.trustTunnel(), TestProxies.olcrtc()],
            [TestProxies.trustTunnel(), TestProxies.outline(), TestProxies.awg()],
            [TestProxies.native()],
            [TestProxies.native(), TestProxies.outline(), TestProxies.awg(), TestProxies.olcrtc(), TestProxies.trustTunnel()],
            [TestProxies.native(), TestProxies.xray(), TestProxies.trustTunnel()],
            [TestProxies.xray()],
        ]
        for profile in profiles {
            let config = try generate(profile)
            let tags = profile.map(\.tag).joined(separator: ", ")
            XCTAssertFalse(routeRules(config).contains { $0["action"] as? String == "resolve" }, tags)
            for proxy in profile {
                XCTAssertEqual(outbound(config, proxy.tag)["udp_domain_resolver"] != nil, proxy.ttUrl != nil, "\(tags): \(proxy.tag)")
            }
        }
    }

    func testRussiaDirectLeavesTrustTunnelItsAddresses() throws {
        let config = try ConfigGenerator.generateFull([TestProxies.native(), TestProxies.trustTunnel()]).singbox
        let result = RussiaDirect.apply(config, RussiaDirect.Options())
        XCTAssertTrue(result.applied, result.state)
        let applied = jsonObject(result.json)
        let rules = routeRules(applied)
        XCTAssertEqual(actions(Array(rules.prefix(2))), ["sniff", "hijack-dns"])
        XCTAssertFalse(rules.contains { $0["action"] as? String == "resolve" })
        XCTAssertNotNil(outbound(applied, "TT")["udp_domain_resolver"])
        // Its own rules come after: the torrents and the Russian names go direct.
        XCTAssertTrue(rules.dropFirst(2).contains { $0["outbound"] as? String == "direct" })
    }

    func testNativeProfileIsUnchanged() throws {
        ProxyParser.lastDns = SubscriptionDns(remoteDns: "udp://8.8.8.8", directDns: "9.9.9.9")
        let config = try generate(TestProxies.native())
        XCTAssertTrue(udpRules(config).isEmpty)
        XCTAssertEqual(dnsServer(config, "dns-remote")["type"] as? String, "udp")
        assertNoLeak(config)
    }

    func testXrayOnlyCarriesUdpAsXudpAndAsksDnsOverTcp() throws {
        ProxyParser.lastDns = SubscriptionDns(remoteDns: "quic://dns.example.net", directDns: "9.9.9.9")
        let config = try generate(TestProxies.xray())
        assertXrayBridge(outbound(config, "XH"), BridgePorts.base)
        // UDP goes to the bridge: nothing refused, nothing resolved on the route.
        XCTAssertTrue(udpRules(config).isEmpty)
        XCTAssertEqual(actions(routeRules(config)), ["sniff", "hijack-dns"])
        assertNoLeak(config)
        // DNS through the bridge goes over its TCP path, as through the others.
        XCTAssertEqual(dnsServer(config, "dns-remote")["type"] as? String, "tls")
        // FakeDNS stays: xray passes the sniffed domain to the server.
        XCTAssertEqual(cacheFile(config)?["store_fakeip"] as? Bool, true)
        XCTAssertNil(dns(config)["strategy"])
    }

    func testXrayOutboundsGetOnePortEachFromTheBase() throws {
        let result = try ConfigGenerator.generateFull([TestProxies.xray("X1"), TestProxies.native(), TestProxies.xray("X2"), TestProxies.outline()])
        let config = jsonObject(result.singbox)
        assertXrayBridge(outbound(config, "X1"), BridgePorts.base)
        assertXrayBridge(outbound(config, "X2"), BridgePorts.base + 1)
        XCTAssertEqual(outbound(config, "OL")["server_port"] as? Int, BridgePorts.base + BridgePorts.outlineOffset)
        // The sidecar serves exactly those ports, by VLESS.
        let inbounds = jsonObject(result.xrayJSON).objects("inbounds")
        XCTAssertEqual(inbounds.map { $0["port"] as? Int ?? -1 }, [BridgePorts.base, BridgePorts.base + 1])
        XCTAssertTrue(inbounds.allSatisfy { $0["protocol"] as? String == "vless" })
    }

    func testXraySidecarHasVlessInboundsWithThePlaceholder() throws {
        let xrayJSON = try XCTUnwrap(ConfigGenerator.generateFull([TestProxies.xray("X1"), TestProxies.xray("X2")]).xrayJSON)
        let root = jsonObject(xrayJSON)
        let inbounds = root.objects("inbounds")
        XCTAssertEqual(inbounds.count, 2)
        for (i, inbound) in inbounds.enumerated() {
            XCTAssertEqual(inbound["tag"] as? String, "vless-in-\(i)")
            XCTAssertEqual(inbound["protocol"] as? String, "vless")
            XCTAssertEqual(inbound["listen"] as? String, BridgePorts.socksHost)
            XCTAssertEqual(inbound["port"] as? Int, BridgePorts.base + i)
            let settings = inbound["settings"] as? [String: Any] ?? [:]
            XCTAssertEqual(settings["decryption"] as? String, "none")
            let clients = settings.objects("clients")
            XCTAssertEqual(clients.count, 1)
            XCTAssertEqual(clients.first?["id"] as? String, BridgeAuth.uuidPlaceholder)
            XCTAssertNil(clients.first?["flow"])
            // Nothing of the SOCKS5 inbound: no UDP port, no auth fields.
            for key in ["udp", "auth", "accounts"] {
                XCTAssertNil(settings[key], key)
            }
            XCTAssertEqual((inbound["sniffing"] as? [String: Any])?["enabled"] as? Bool, true)
        }
        // Routing stays 1:1, inbound tag to outbound tag.
        let rules = (root["routing"] as? [String: Any] ?? [:]).objects("rules")
        XCTAssertEqual(rules.map { strings($0["inboundTag"])?.first ?? "" }, ["vless-in-0", "vless-in-1"])
        XCTAssertEqual(rules.map { $0["outboundTag"] as? String ?? "" }, ["proxy-0", "proxy-1"])
        XCTAssertFalse(xrayJSON.contains("socks"))
    }

    func testXrayOutboundWrittenAsSocksBeforeBecomesVless() throws {
        // The same ProxyConfig, its outbound as the generator wrote it before.
        var proxy = TestProxies.xray()
        proxy.outbound = ["type": "socks", "tag": "XH", "server": BridgePorts.socksHost, "server_port": BridgePorts.base,
                          "version": "5", "network": "tcp"]
        let config = try generate(proxy)
        assertXrayBridge(outbound(config, "XH"), BridgePorts.base)
        XCTAssertTrue(udpRules(config).isEmpty)
    }

    func testTheUdpRefusalIsTheLastRuleWhereNoProxyCarriesUdp() throws {
        let naive = ProxyConfig(tag: "NV", type: "naive", server: "192.0.2.50", serverPort: 443,
                                outbound: ["type": "naive", "tag": "NV", "server": "192.0.2.50", "server_port": 443])
        for proxies in [[TestProxies.olcrtc()], [naive], [TestProxies.olcrtc("O1"), naive]] {
            let config = try generate(proxies)
            let rules = routeRules(config)
            let tags = proxies.map(\.tag).joined(separator: ", ")
            XCTAssertEqual(actions(rules), ["sniff", "hijack-dns", "route", "reject"], tags)
            XCTAssertTrue(rules.count >= 2 && isNtp(rules[rules.count - 2]), tags)
            XCTAssertTrue(same(rules.last, udpRejectRule), tags)
        }
    }

    func testNoUdpRefusalWhereAProxyCarriesUdp() throws {
        let naiveUot = ProxyConfig(tag: "NU", type: "naive", server: "192.0.2.51", serverPort: 443,
                                   outbound: ["type": "naive", "tag": "NU", "server": "192.0.2.51", "server_port": 443,
                                              "udp_over_tcp": ["enabled": true]])
        let profiles: [[ProxyConfig]] = [
            [TestProxies.xray(), TestProxies.native()], [TestProxies.xray(), TestProxies.outline()],
            [TestProxies.olcrtc(), TestProxies.awg()], [naiveUot], [TestProxies.native()],
            [TestProxies.trustTunnel()], [TestProxies.xray("X1"), TestProxies.olcrtc("O1"), TestProxies.trustTunnel("T1")],
            [TestProxies.xray()], [TestProxies.xray("X2"), TestProxies.olcrtc("O2")],
        ]
        for proxies in profiles {
            let config = try generate(proxies)
            // No refusal; a profile with FakeDNS and TrustTunnel resolves UDP names on the route instead.
            XCTAssertFalse(udpRules(config).contains { $0["action"] as? String == "reject" }, proxies.map(\.tag).joined(separator: ", "))
        }
    }

    func testWhatCarriesUdp() {
        func ob(_ type: String, _ fields: [String: Any] = [:]) -> [String: Any] {
            var outbound: [String: Any] = ["type": type]
            for (key, value) in fields {
                outbound[key] = value
            }
            return outbound
        }
        XCTAssertTrue(ConfigGenerator.carriesUdp(ob("shadowsocks")))
        XCTAssertTrue(ConfigGenerator.carriesUdp(ob("vless")))
        XCTAssertFalse(ConfigGenerator.carriesUdp(ob("vless", ["network": "tcp"])))
        XCTAssertTrue(ConfigGenerator.carriesUdp(ob("hysteria2", ["network": "udp"])))
        XCTAssertFalse(ConfigGenerator.carriesUdp(ob("socks", ["network": "tcp"])))
        XCTAssertTrue(ConfigGenerator.carriesUdp(ob("socks", ["udp_over_tcp": ["enabled": true, "version": 2]])))
        XCTAssertFalse(ConfigGenerator.carriesUdp(ob("naive")))
        XCTAssertTrue(ConfigGenerator.carriesUdp(ob("naive", ["udp_over_tcp": true])))
        XCTAssertTrue(ConfigGenerator.carriesUdp(ob("naive", ["udp_over_tcp": ["enabled": true]])))
        XCTAssertFalse(ConfigGenerator.carriesUdp(ob("http")))
        for type in ["selector", "urltest", "direct", "block", "dns"] {
            XCTAssertFalse(ConfigGenerator.carriesUdp(ob(type)), type)
        }
        // The outbound to the xray bridge, and the socks one it replaces.
        XCTAssertTrue(ConfigGenerator.carriesUdp(ConfigGenerator.xrayBridgeOutbound(tag: "XH", port: BridgePorts.base)))
        XCTAssertFalse(ConfigGenerator.carriesUdp(ob("socks", ["server": BridgePorts.socksHost, "network": "tcp"])))
    }

    func testDnsOverTcpWhereverABridgeCanBePicked() throws {
        XCTAssertFalse(ConfigGenerator.dnsOverTcp(try generate(TestProxies.native())))
        for bridge in [TestProxies.outline(), TestProxies.outlineDynamic(), TestProxies.awg(), TestProxies.olcrtc(), TestProxies.trustTunnel(), TestProxies.xray()] {
            XCTAssertTrue(ConfigGenerator.dnsOverTcp(try generate(bridge)), bridge.tag)
        }
        XCTAssertTrue(ConfigGenerator.dnsOverTcp(try generate(TestProxies.native(), TestProxies.awg())))
        XCTAssertTrue(ConfigGenerator.dnsOverTcp(try generate(TestProxies.native(), TestProxies.xray())))
        // A config generated before UDP: every bridge outbound had network = tcp.
        let old = editingOutbound(try generate(TestProxies.outline()), "OL") {
            $0["udp_over_tcp"] = nil
            $0["network"] = "tcp"
        }
        XCTAssertTrue(ConfigGenerator.dnsOverTcp(old))
        // A vless outbound to a server of its own is no bridge.
        let vless = ProxyConfig(tag: "VL", type: "vless", server: "192.0.2.60", serverPort: 443,
                                outbound: ["type": "vless", "tag": "VL", "server": "192.0.2.60", "server_port": 443,
                                           "uuid": "a3482e88-686a-4a58-8126-99c9df64b7bf", "packet_encoding": "xudp"])
        XCTAssertFalse(ConfigGenerator.dnsOverTcp(try generate(vless)))
        // naive carries no UDP (our naive servers are Caddy, without UDP over TCP):
        // chosen by hand it leaves a UDP DNS server without an answer.
        let naive = ProxyConfig(tag: "AL11N", type: "naive", server: "n.example.net", serverPort: 443,
                                outbound: ["type": "naive", "tag": "AL11N", "server": "n.example.net", "server_port": 443,
                                           "username": "u", "password": "p",
                                           "tls": ["enabled": true, "server_name": "n.example.net"]])
        XCTAssertTrue(ConfigGenerator.dnsOverTcp(try generate(naive)))
        XCTAssertTrue(ConfigGenerator.dnsOverTcp(try generate(vless, naive)))
    }

    func testAProxyWithoutUdpIsOneThatCannotCarryItNotAGroup() {
        XCTAssertTrue(ConfigGenerator.carriesNoUdp(["type": "naive"]))
        XCTAssertFalse(ConfigGenerator.carriesNoUdp(["type": "naive", "udp_over_tcp": ["enabled": true]]))
        XCTAssertTrue(ConfigGenerator.carriesNoUdp(["type": "http"]))
        XCTAssertTrue(ConfigGenerator.carriesNoUdp(["type": "socks", "network": "tcp"]))
        for type in ["vless", "hysteria2", "trojan", "shadowsocks", "socks"] {
            XCTAssertFalse(ConfigGenerator.carriesNoUdp(["type": type]), type)
        }
        for type in ["selector", "urltest", "direct", "block", "dns"] {
            XCTAssertFalse(ConfigGenerator.carriesNoUdp(["type": type]), type)
        }
    }

    func testTcpDnsTypes() {
        XCTAssertEqual(ConfigGenerator.tcpDnsType("udp"), "tcp")
        XCTAssertEqual(ConfigGenerator.tcpDnsType("quic"), "tls")
        XCTAssertEqual(ConfigGenerator.tcpDnsType("h3"), "https")
        for type in ["tcp", "tls", "https"] {
            XCTAssertEqual(ConfigGenerator.tcpDnsType(type), type)
        }
    }

    func testSidecarsAreStillBuilt() throws {
        let result = try ConfigGenerator.generateFull([TestProxies.outline(), TestProxies.awg(), TestProxies.olcrtc(), TestProxies.trustTunnel()])
        XCTAssertNotNil(result.outlineJSON)
        XCTAssertNotNil(result.wireproxyJSON)
        XCTAssertNotNil(result.olcrtcJSON)
        XCTAssertNotNil(result.ttJSON)
        XCTAssertNil(result.xrayJSON)
        let config = jsonObject(result.singbox)
        XCTAssertEqual(outbound(config, "OL")["server_port"] as? Int, BridgePorts.base + BridgePorts.outlineOffset)
        XCTAssertEqual(outbound(config, "AWG")["server_port"] as? Int, BridgePorts.base + BridgePorts.wgOffset)
        XCTAssertEqual(outbound(config, "OLC")["server_port"] as? Int, BridgePorts.base + BridgePorts.olcrtcOffset)
        XCTAssertEqual(outbound(config, "TT")["server_port"] as? Int, BridgePorts.base + BridgePorts.trusttunnelOffset)
    }

    func testRegeneratingTheSameProxiesGivesTheSameOutbounds() throws {
        // Android's generateFull rewrites ProxyConfig.outbound in place.
        let proxies = [TestProxies.outline(), TestProxies.olcrtc(), TestProxies.trustTunnel(), TestProxies.xray()]
        let first = try ConfigGenerator.generateFull(proxies).singbox
        let second = try ConfigGenerator.generateFull(proxies).singbox
        XCTAssertEqual(canonical(jsonObject(first)["outbounds"]), canonical(jsonObject(second)["outbounds"]))
    }

    func testTrustTunnelOutboundWrittenTcpOnlyBeforeLosesTheLimit() throws {
        // The same ProxyConfig, its outbound as the generator wrote it before.
        var proxy = TestProxies.trustTunnel()
        proxy.outbound["network"] = "tcp"
        let config = try generate(proxy)
        assertCarriesPlainUdp(outbound(config, "TT"))
        XCTAssertTrue(udpRules(config).isEmpty)
    }
}
