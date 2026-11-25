@testable import Library
import Foundation
import Network
import XCTest

/// Port of OutlineDynamicKeysTest.kt.
final class OutlineDynamicKeysTests: XCTestCase {
    private func ports(_ json: String) -> [Int] {
        jsonObject(json).objects("endpoints").map { $0["port"] as? Int ?? -1 }
    }

    func testAnEndpointWhoseDynamicKeyNeverCameIsLeftOutTheOthersKeepTheirPorts() throws {
        let sidecar = """
        {"endpoints":[
            {"dynamicUrl":"ssconf://keys.example/a","port":43890},
            {"url":"ss://YWVzLTI1Ni1nY206c2VjcmV0@1.2.3.4:443#t","port":43891},
            {"dynamicUrl":"ssconf://keys.example/b","url":"  ","port":43892}
        ]}
        """
        XCTAssertEqual(ports(try XCTUnwrap(OutlineDynamicKeys.dropUnresolved(sidecar))), [43891])
    }

    func testNoEndpointWithAKeyLeavesNothingToStart() {
        XCTAssertNil(OutlineDynamicKeys.dropUnresolved(#"{"endpoints":[{"dynamicUrl":"ssconf://keys.example/a","port":43890}]}"#))
    }

    func testASidecarWhereEveryEndpointHasAKeyIsReturnedAsItIs() {
        let sidecar = #"{"endpoints":[{"dynamicUrl":"ssconf://keys.example/a","url":"ss://YWVzLTI1Ni1nY206c2VjcmV0@1.2.3.4:443#t","port":43890}]}"#
        XCTAssertEqual(OutlineDynamicKeys.dropUnresolved(sidecar), sidecar)
    }

    // MARK: fetching (as Android OutlineDynamicKeysTest, 5.6.8)

    private typealias Fetch = OutlineDynamicKeys.Fetch

    private func resolve(
        _ sidecar: String, earlier: TimeInterval = 6, without: TimeInterval = 20, cache: UserDefaults? = nil,
        _ fetch: @escaping @Sendable (String, TimeInterval) async -> Fetch
    ) async -> OutlineDynamicKeys.Resolution {
        await OutlineDynamicKeys.resolve(sidecar, waitWithEarlier: earlier, waitWithoutEarlier: without, fetch: fetch, cache: cache)
    }

    func testEachKeyGetsItsOutcomeAndOnlyKeysThatCameOrWereKeptFillTheSidecar() async throws {
        let sidecar = """
        {"endpoints":[
            {"dynamicUrl":"ssconf://new.example/a","url":"ss://old@1.1.1.1:1#x","port":43890},
            {"dynamicUrl":"ssconf://kept.example/b","url":"ss://kept@2.2.2.2:2#y","port":43891},
            {"dynamicUrl":"ssconf://none.example/c","port":43892}
        ]}
        """
        let resolution = await resolve(sidecar) { url, _ in
            if url.contains("new.example") { return Fetch(url: "ss://new@3.3.3.3:3#x", error: nil) }
            if url.contains("kept.example") { return Fetch(url: nil, error: "HTTP 503") }
            return Fetch(url: nil, error: "NSURLErrorDomain -1001: The request timed out.")
        }
        XCTAssertEqual(resolution.outcomes.map(\.host), ["new.example", "kept.example", "none.example"])
        XCTAssertEqual(resolution.outcomes.map(\.port), [43890, 43891, 43892])
        XCTAssertEqual(resolution.outcomes.map(\.state), [.fetched, .kept, .none])
        XCTAssertEqual(resolution.outcomes.map(\.changed), [true, false, false])
        XCTAssertEqual(resolution.outcomes[1].reason, "HTTP 503")
        let urls = jsonObject(resolution.sidecar).objects("endpoints").map { $0["url"] as? String }
        XCTAssertEqual(urls, ["ss://new@3.3.3.3:3#x", "ss://kept@2.2.2.2:2#y", nil])
    }

    func testTheCachedKeyIsTheEarlierOneAndAFetchedKeyIsCached() async throws {
        let suite = "vpn4tv.tests.\(UUID().uuidString)"
        let cache = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { cache.removePersistentDomain(forName: suite) }
        cache.set("ss://cached@4.4.4.4:4#c", forKey: "vpn4tv.outlineKey.ssconf://cached.example/a")
        let sidecar = #"{"endpoints":[{"dynamicUrl":"ssconf://cached.example/a","port":43890},{"dynamicUrl":"ssconf://fresh.example/b","port":43891}]}"#
        let limits = Limits()
        let resolution = await resolve(sidecar, cache: cache) { url, seconds in
            await limits.add(URL(string: url)!.host!, seconds)
            return url.contains("fresh") ? Fetch(url: "ss://fresh@5.5.5.5:5#f", error: nil) : Fetch(url: nil, error: "x")
        }
        let waited = await limits.all
        XCTAssertEqual(waited, ["cached.example": 6, "fresh.example": 20])
        XCTAssertEqual(resolution.outcomes.map(\.state), [.kept, .fetched])
        XCTAssertEqual(jsonObject(resolution.sidecar).objects("endpoints").map { $0["url"] as? String }, ["ss://cached@4.4.4.4:4#c", "ss://fresh@5.5.5.5:5#f"])
        XCTAssertEqual(cache.string(forKey: "vpn4tv.outlineKey.ssconf://fresh.example/b"), "ss://fresh@5.5.5.5:5#f")
    }

    func testKeysAreFetchedAtOnceAndASlowOneDoesNotHoldTheStartPastItsWait() async {
        let sidecar = #"{"endpoints":[{"dynamicUrl":"ssconf://slow.example/a","url":"ss://x@1.1.1.1:1#x","port":43890},{"dynamicUrl":"ssconf://quick.example/b","port":43891}]}"#
        let started = Date()
        let resolution = await resolve(sidecar, earlier: 0.3, without: 1) { url, _ in
            try? await Task.sleep(nanoseconds: url.contains("slow") ? 5_000_000_000 : 500_000_000)
            return Fetch(url: url.contains("slow") ? nil : "ss://q@2.2.2.2:2#q", error: nil)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.5)
        XCTAssertEqual(resolution.outcomes.map(\.state), [.kept, .fetched])
        XCTAssertEqual(resolution.outcomes[0].reason, "no answer in 0 s")
    }

    func testASidecarWithoutDynamicKeysIsLeftAlone() async {
        let sidecar = #"{"endpoints":[{"url":"ss://x@1.1.1.1:1#x","port":43890}]}"#
        let resolution = await resolve(sidecar) { _, _ in
            XCTFail("nothing to fetch")
            return Fetch(url: nil, error: nil)
        }
        XCTAssertEqual(resolution.sidecar, sidecar)
        XCTAssertTrue(resolution.outcomes.isEmpty)
    }

    func testReasonsAreShortWithoutLinksOrAddressesAndKeepPorts() {
        let timeout = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut, userInfo: [NSLocalizedDescriptionKey: "The request timed out."])
        XCTAssertEqual(OutlineDynamicKeys.shortReason(timeout), "NSURLErrorDomain -1001: The request timed out.")
        let withLink = NSError(domain: "x", code: 1, userInfo: [NSLocalizedDescriptionKey: "failed https://keys.example/secret at 198.51.100.4:443"])
        XCTAssertEqual(OutlineDynamicKeys.shortReason(withLink), "x 1: failed <link> at <address>:443")
        XCTAssertEqual(OutlineDynamicKeys.withoutAddresses("read [2001:db8::1]:443: reset"), "read <address>:443: reset")
        XCTAssertEqual(OutlineDynamicKeys.withoutAddresses("dial fe80::1%en0 and 10.0.0.1"), "dial <address> and <address>")
        XCTAssertEqual(OutlineDynamicKeys.host("ssconf://keys.example/abc#name"), "keys.example")
    }

    func testTheLinesSupportReads() {
        typealias O = OutlineDynamicKeys.Outcome
        XCTAssertEqual(OutlineDynamicKeys.line(O(host: "k.example", port: 43890, state: .fetched, reason: nil, changed: true)),
                       "outline key from k.example (port 43890): fetched, a new one")
        XCTAssertEqual(OutlineDynamicKeys.line(O(host: "k.example", port: 43890, state: .kept, reason: "HTTP 503", changed: false)),
                       "outline key from k.example (port 43890): not fetched (HTTP 503), the last one that worked is used")
        XCTAssertEqual(OutlineDynamicKeys.line(O(host: "k.example", port: 43890, state: .none, reason: "HTTP 503", changed: false)),
                       "outline key from k.example (port 43890): not fetched (HTTP 503), none ever was: this server is left out")
    }

    func testServersWithoutAKeyLeaveTheGroupsAndNoneLeftStopsTheStart() throws {
        let config = """
        {"outbounds":[
            {"type":"selector","tag":"select","outbounds":["auto","a","b","plain"],"default":"auto"},
            {"type":"urltest","tag":"auto","outbounds":["a","b","plain"]},
            {"type":"socks","tag":"a","server":"\(BridgePorts.socksHost)","server_port":43890},
            {"type":"socks","tag":"b","server":"\(BridgePorts.socksHost)","server_port":43891},
            {"type":"shadowsocks","tag":"plain","server":"203.0.113.1","server_port":8388},
            {"type":"direct","tag":"direct"}
        ]}
        """
        typealias O = OutlineDynamicKeys.Outcome
        let outcomes = [
            O(host: "a.example", port: 43890, state: .none, reason: "x", changed: false),
            O(host: "b.example", port: 43891, state: .kept, reason: "x", changed: false),
        ]
        let dead = OutlineDynamicKeys.deadTags(config: config, outcomes: outcomes)
        XCTAssertEqual(dead, ["a"])
        let served = try XCTUnwrap(OutlineDynamicKeys.withoutServers(dead, config: config))
        let groups = Dictionary(uniqueKeysWithValues: jsonObject(served).objects("outbounds").map { ($0["tag"] as? String ?? "", $0["outbounds"] as? [String]) })
        XCTAssertEqual(groups["select"] ?? nil, ["auto", "b", "plain"])
        XCTAssertEqual(groups["auto"] ?? nil, ["b", "plain"])
        XCTAssertEqual(OutlineDynamicKeys.withoutServers([], config: config), config)
        XCTAssertNil(OutlineDynamicKeys.withoutServers(["a", "b", "plain"], config: config))
        let foreign = #"{"outbounds":[{"type":"socks","tag":"a","server":"127.0.0.1","server_port":43890}]}"#
        XCTAssertEqual(OutlineDynamicKeys.withoutServers(["a"], config: foreign), foreign)
    }

    // MARK: the fetch after the start, through the core's entry

    func testTheEntryGoesInWithItsUserAndARuleAheadOfAllOthersToSelect() throws {
        let config = """
        {"inbounds":[{"type":"tun","tag":"tun-in"}],
         "outbounds":[
            {"type":"selector","tag":"select","outbounds":["auto","a"],"default":"auto"},
            {"type":"urltest","tag":"auto","outbounds":["a"]},
            {"type":"direct","tag":"a"}],
         "route":{"rules":[{"action":"sniff"},{"protocol":"dns","action":"hijack-dns"}],"final":"select"}}
        """
        let entry = OutlineDynamicKeys.Entry(port: 50123, username: "u", password: "p")
        let root = jsonObject(try XCTUnwrap(OutlineDynamicKeys.withEntry(entry, config: config)))
        let inbounds = root.objects("inbounds")
        XCTAssertEqual(inbounds.map { $0["tag"] as? String }, ["tun-in", "vpn4tv-outline-key"])
        XCTAssertEqual(inbounds[1]["type"] as? String, "socks")
        XCTAssertEqual(inbounds[1]["listen"] as? String, BridgePorts.socksHost)
        XCTAssertEqual(inbounds[1]["listen_port"] as? Int, 50123)
        XCTAssertEqual(inbounds[1]["users"] as? [[String: String]], [["username": "u", "password": "p"]])
        let rules = (root["route"] as? [String: Any])?["rules"] as? [[String: Any]] ?? []
        XCTAssertEqual(rules.count, 3)
        XCTAssertEqual(rules[0]["inbound"] as? [String], ["vpn4tv-outline-key"])
        XCTAssertEqual(rules[0]["action"] as? String, "route")
        XCTAssertEqual(rules[0]["outbound"] as? String, "select")
        XCTAssertEqual(rules[1]["action"] as? String, "sniff")
        // Not our groups: no entry, no fetch after the start.
        XCTAssertNil(OutlineDynamicKeys.withEntry(entry, config: #"{"outbounds":[{"type":"direct","tag":"direct"}]}"#))
    }

    func testAFreshEntryHasAFreePortAPairOfItsOwnAndASessionThatNeverGoesAround() throws {
        let a = try XCTUnwrap(OutlineDynamicKeys.Entry.fresh())
        let b = try XCTUnwrap(OutlineDynamicKeys.Entry.fresh())
        XCTAssertNotEqual(a.password, b.password)
        XCTAssertNotEqual(a.username, b.username)
        XCTAssertEqual(a.password.count, 48)
        // Free: a listener can take it.
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        defer { close(socket) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(a.port).bigEndian
        address.sin_addr.s_addr = inet_addr(BridgePorts.socksHost)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        XCTAssertEqual(bound, 0)
        if #available(macOS 14.0, *) {
            let proxies = a.session().configuration.proxyConfigurations
            XCTAssertEqual(proxies.count, 1)
            XCTAssertEqual(proxies.first?.allowFailover, false)
        }
    }

    func testTheFetchAfterTheStartTakesOnlyItsPortsAndLeavesTheOthersAsTheyAre() async throws {
        let sidecar = """
        {"endpoints":[
            {"dynamicUrl":"ssconf://a.example/k","url":"ss://a@1.1.1.1:1#a","port":43890},
            {"dynamicUrl":"ssconf://b.example/k","port":43891}
        ]}
        """
        let asked = Limits()
        let resolution = await OutlineDynamicKeys.resolve(
            sidecar, onlyPorts: [43891], waitWithEarlier: 20, waitWithoutEarlier: 20,
            fetch: { url, seconds in
                await asked.add(url, seconds)
                return Fetch(url: "ss://b@2.2.2.2:2#b", error: nil)
            },
            cache: nil
        )
        let all = await asked.all
        XCTAssertEqual(all, ["ssconf://b.example/k": 20])
        XCTAssertEqual(resolution.outcomes.map(\.port), [43891])
        XCTAssertEqual(resolution.outcomes.map(\.state), [.fetched])
        XCTAssertEqual(resolution.outcomes.map(\.changed), [true])
        let urls = jsonObject(resolution.sidecar).objects("endpoints").map { $0["url"] as? String }
        XCTAssertEqual(urls, ["ss://a@1.1.1.1:1#a", "ss://b@2.2.2.2:2#b"])
    }

    func testTheFetchAfterTheStartReplacesTheOutcomesOfItsPortsAndSaysSo() {
        typealias O = OutlineDynamicKeys.Outcome
        let old = [
            O(host: "a.example", port: 43890, state: .kept, reason: "x", changed: false),
            O(host: "b.example", port: 43891, state: .none, reason: "x", changed: false),
        ]
        let new = [O(host: "b.example", port: 43891, state: .fetched, reason: nil, changed: true)]
        XCTAssertEqual(OutlineDynamicKeys.merged(old, with: new), [old[0], new[0]])
        XCTAssertEqual(OutlineDynamicKeys.line(new[0], again: true),
                       "outline key from b.example (port 43891), again after the start: fetched, a new one")
        XCTAssertEqual(OutlineDynamicKeys.line(old[0], again: true),
                       "outline key from a.example (port 43890), again after the start: not fetched (x), the last one that worked is used")
    }
}

private actor Limits {
    private(set) var all: [String: TimeInterval] = [:]
    func add(_ host: String, _ seconds: TimeInterval) { all[host] = seconds }
}
