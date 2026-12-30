@testable import Library
import Compression
import Foundation
import XCTest

/// Port of KeyPageTest.kt: the key pages of VPN Generator and its clones. Every
/// key, host and password below is made up.
final class KeyPageTests: XCTestCase {
    private let id = "11111111-2222-4333-8444-555555555555"
    private let sub = "https://sub.example/s/AbCd"
    private var main: [String: Any] {
        ["id": id, "port": 443, "address": "a.example", "shortId": "0011aabb", "publicKey": "AQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyA", "serverName": "www.example.com"]
    }

    private let shadowsocks: [String: Any] = [
        "host": "a.example", "port": 24203, "cipher": "chacha20-ietf-poly1305", "password": String(repeating: "p", count: 20), "outline": ["prefix": "HTTP/1.1 "],
    ]
    private let config: [String: Any] = ["name": "VPN_99_1700000000", "domain": "k.example", "version": 1]
    private var whole: [String: Any] { ["config": config, "protocol0": main, "shadowsocks": shadowsocks, "subscription": [sub]] }
    private var server: String { "vless://\(id)@s1.example:443?type=tcp#S1" }

    /// base58 of a zlib or gzip stream, as the pages make it.
    private func pack(_ json: [String: Any], gzip: Bool = true) throws -> String {
        let plain = [UInt8](try JSONSerialization.data(withJSONObject: json))
        var deflate = [UInt8](repeating: 0, count: plain.count + 1024)
        deflate = Array(deflate[..<compression_encode_buffer(&deflate, deflate.count, plain, plain.count, nil, COMPRESSION_ZLIB)])
        // Neither checksum is read. gzip: with a file name, which some writers put.
        let bytes = gzip ? [0x1F, 0x8B, 8, 8, 0, 0, 0, 0, 0, 3] + Array("key.json".utf8) + [0] + deflate + [UInt8](repeating: 0, count: 8)
            : [0x78, 0x9C] + deflate + [0, 0, 0, 0]
        let alphabet = Array("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz")
        var digits: [Int] = [] // the least first
        for byte in bytes {
            var carry = Int(byte)
            for index in digits.indices {
                carry += digits[index] << 8
                digits[index] = carry % 58
                carry /= 58
            }
            while carry > 0 { digits.append(carry % 58); carry /= 58 }
        }
        return String(digits.reversed().map { alphabet[$0] })
    }

    private func page(_ json: [String: Any]) throws -> KeyPage { try XCTUnwrap(KeyPage.read("vgc://" + pack(json))) }
    private func answer(_ body: String, _ title: String? = nil) -> SubscriptionFetchResult {
        SubscriptionFetchResult(content: body, title: title, updateIntervalHours: 12, userInfo: nil)
    }

    private func tags(_ body: String) -> [String] { ProxyParser.parseSubscription(body).map(\.tag) }

    func testEveryFormOfTheLinkIsRead() throws {
        for gzip in [true, false] {
            let data = try pack(whole, gzip: gzip)
            for link in [
                "https://s3.example.com/storage/g19n.html?search=\(data)", "https://s3.example.com/g19n.html?lang=ru&search=\(data)&x=1",
                "g19://open?search=\(data)", "g19://\(data)", "vgc://\(data)", "https://key.example/vgc://\(data)", "breakfast://\(data)",
            ] {
                let page = try XCTUnwrap(KeyPage.read(link), String(link.prefix(30)))
                XCTAssertEqual(page.address, link)
                XCTAssertEqual(page.subscription, sub)
                XCTAssertEqual(page.links.count, 2)
                XCTAssertEqual(page.name, "VPN_99_1700000000")
                XCTAssertEqual(KeyPage.unfold(link), [link])
                XCTAssertEqual(ManualImporter.preview("Ваш ключ: \(link)\nСпасибо"), .link("sub.example"))
            }
        }
    }

    func testTheWordsAroundTheLinkAreNotItsAddress() throws {
        let link = try "https://s3.example.com/g19n.html?search=" + pack(whole)
        for text in ["Вот мой ключ: \(link)", "\(link) не работает", "<a href=\"\(link)\">ключ</a>", "ключ\t\(link)\tздесь"] {
            XCTAssertEqual(KeyPage.read(text)?.address, link)
        }
    }

    func testTheServersOfThePageAreReadByTheParser() throws {
        let links = try page(whole).links
        XCTAssertEqual(links[1], "ss://Y2hhY2hhMjAtaWV0Zi1wb2x5MTMwNTpwcHBwcHBwcHBwcHBwcHBwcHBwcA==@a.example:24203?prefix=HTTP%2F1.1%20#VPN_99_1700000000%20SS")
        let servers = ProxyParser.parseSubscription(links.joined(separator: "\n"))
        XCTAssertEqual(servers.map(\.tag), ["VPN_99_1700000000", "VPN_99_1700000000 SS"])
        XCTAssertEqual(servers[0].outbound.str("flow"), "xtls-rprx-vision")
        let tls = try XCTUnwrap(servers[0].outbound.obj("tls"))
        XCTAssertEqual(tls.str("server_name"), "www.example.com")
        XCTAssertEqual(tls.obj("reality")?.str("public_key"), main.str("publicKey"))
        XCTAssertEqual(tls.obj("reality")?.str("short_id"), "0011aabb")
        XCTAssertNotNil(servers[1].outlineUrl)
    }

    func testSeveralMainServersComeByPriorityWithoutTheSpareOnes() throws {
        func at(_ host: String, _ more: [String: Any]) -> [String: Any] { main.merging(["address": host]) { $1 }.merging(more) { $1 } }
        let page = try self.page(["config": config, "protocol0": [at("c.example", ["priority": 3]), at("f.example", ["fallback": true]), at("b.example", ["priority": 1])]])
        XCTAssertNil(page.subscription)
        XCTAssertEqual(ProxyParser.parseSubscription(page.links.joined(separator: "\n")).map { "\($0.server) \($0.tag)" },
                       ["b.example VPN_99_1700000000", "c.example VPN_99_1700000000 2"])
        // Without a subscription there is nothing to renew: the servers themselves are added, not an address.
        XCTAssertEqual(KeyPage.unfold(page.address), page.links)
        XCTAssertEqual(ManualImporter.preview(page.address), .servers(2))
    }

    func testAmneziaWgIsWrittenInTheWordsOfOurLinks() throws {
        let peer: [String: Any] = ["Endpoint": "w.example:51820", "PublicKey": "cHVibGlj", "PresharedKey": "c2hhcmVk"]
        let own: [String: Any] = ["Address": "10.8.0.2/32, fd00::2/128", "PrivateKey": "cHJpdmF0ZQ+/="]
        let disguise: [String: Any] = ["Jc": 4, "Jmin": 40, "Jmax": 70, "S1": 10, "S2": 20, "H1": 1, "H2": 2, "H3": 3, "H4": 4]
        let link = try XCTUnwrap(page(["config": config, "wireguard": ["Interface": own.merging(disguise) { $1 }, "Peer": peer]]).links.first)
        XCTAssertEqual(link, "wg://w.example:51820?local_address=10.8.0.2%2F32%2Cfd00%3A%3A2%2F128&private_key=cHJpdmF0ZQ%2B%2F%3D&peer_public_key=cHVibGlj"
            + "&server=w.example&server_port=51820&pre_shared_key=c2hhcmVk&awg_jc=4&fake_packets=40-70&fake_packets_size=10-20"
            + "&awg_h1=1&awg_h2=2&awg_h3=3&awg_h4=4#VPN_99_1700000000%20AWG")
        let ini = try XCTUnwrap(ProxyParser.parseSubscription(link).first?.awgIni)
        for line in ["PrivateKey = cHJpdmF0ZQ+/=", "Jmin = 40", "Jmax = 70", "S1 = 10", "S2 = 20", "Endpoint = w.example:51820"] {
            XCTAssertTrue(ini.components(separatedBy: "\n").contains(line), line)
        }
        // A plain WireGuard is left out: nothing usable is left of this page.
        XCTAssertEqual(try page(["config": config, "wireguard": ["Interface": own, "Peer": peer]]).links, [])
    }

    func testEverythingElseIsReadAsBefore() throws {
        for text in try [
            "https://sub.example.com/api/v1/client?token=abcdef", "https://sub.example.com/s/x?search=" + String(repeating: "A", count: 80), "ssconf://k.example/x",
            server, "https://api.vpn4tv.com/configs/1/abc", "как подключить телевизор?", "",
            "https://x.example/p?search=" + pack(["hello": String(repeating: "мир", count: 20)]), "https://x.example/p?search=" + String(repeating: "z", count: 9000),
        ] {
            XCTAssertNil(KeyPage.read(text), String(text.prefix(40)))
            XCTAssertEqual(KeyPage.unfold(text), [text])
        }
    }

    func testASmallLinkThatUnpacksToMegabytesIsRefused() throws {
        let bomb = try pack(["protocol0": main, "x": String(repeating: "a", count: 3_000_000)])
        XCTAssertLessThan(bomb.count, 8000)
        let from = Date()
        XCTAssertNil(KeyPage.read("https://x.example/p?search=\(bomb)"))
        XCTAssertLessThan(Date().timeIntervalSince(from), 5)
    }

    func testServersThatCannotStandInALinkAreLeftOut() throws {
        for host in ["a.example/x", "u@a.example", "a.example?x=1", "a b", ""] {
            XCTAssertEqual(try page(["protocol0": main.merging(["address": host]) { $1 }]).links, [], host)
        }
        XCTAssertEqual(try page(["protocol0": main.merging(["port": 70000]) { $1 }]).links, [])
        XCTAssertTrue(try page(["protocol0": main.merging(["address": "2001:db8::1"]) { $1 }]).links[0].contains("@[2001:db8::1]:443?"))
    }

    func testADownloadPutsTheServersOfThePageAfterTheSubscription() async throws {
        let page = try self.page(whole)
        for adding in [true, false] {
            for body in ["\(server)\n", Data("\(server)\n".utf8).base64EncodedString()] {
                var asked: [String] = []
                let got = try await SubscriptionInfo.throughPage(page, adding: adding) { asked.append($0); return self.answer(body, "OTTER") }
                XCTAssertEqual(asked, [sub])
                XCTAssertEqual(tags(got.content), ["S1", "VPN_99_1700000000", "VPN_99_1700000000 SS"])
                XCTAssertEqual(got.title, "OTTER")
                XCTAssertEqual(got.updateIntervalHours, 12)
            }
            // The page's name is for a new key only: a refresh renames the key after the title.
            let nameless = try await SubscriptionInfo.throughPage(page, adding: adding) { _ in self.answer(self.server) }
            XCTAssertEqual(nameless.title, adding ? "VPN_99_1700000000" : nil)
            // A subscription that is a whole config stays as it is.
            let native = #"{"inbounds":[{"type":"tun"}],"outbounds":[{"type":"direct","tag":"direct"}]}"#
            let kept = try await SubscriptionInfo.throughPage(page, adding: adding) { _ in self.answer(native) }
            XCTAssertEqual(kept.content, native)
        }
    }

    func testASilentSubscriptionLeavesThePagesServersOnlyToANewKey() async throws {
        let page = try self.page(whole)
        let fails: (String) async throws -> SubscriptionFetchResult = { _ in throw URLError(.timedOut) }
        for bad in [fails, { _ in self.answer("<!DOCTYPE html><html></html>") }, { _ in self.answer("") }] {
            let got = try await SubscriptionInfo.throughPage(page, adding: true, download: bad)
            XCTAssertEqual(got.content, page.links.joined(separator: "\n"))
        }
        // At a refresh the servers of the subscription would go out of the key: it fails, and the files stay.
        await assertThrows { try await SubscriptionInfo.throughPage(page, adding: false, download: fails) }
        let empty = try await SubscriptionInfo.throughPage(page, adding: false) { _ in self.answer("<html></html>") }
        XCTAssertEqual(tags(empty.content), [])
        // Nothing but a subscription in the page: its failure is the answer.
        let only = try self.page(["config": config, "subscription": [sub]])
        await assertThrows { try await SubscriptionInfo.throughPage(only, adding: true, download: fails) }
    }

    private func assertThrows(_ run: () async throws -> SubscriptionFetchResult, line: UInt = #line) async {
        do { _ = try await run(); XCTFail("no error", line: line) } catch {}
    }
}
