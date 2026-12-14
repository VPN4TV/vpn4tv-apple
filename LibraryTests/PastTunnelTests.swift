@testable import Library
import Foundation
import XCTest

/// The way past the tunnel (PastTunnel): the app's message, the extension's
/// answer, and what the extension refuses to carry.
final class PastTunnelTests: XCTestCase {
    private let ask = PastTunnel.Request(url: "https://api.vpn4tv.com/gen", headers: ["User-Agent": "VPN4TV-Apple/test"], timeout: 5)

    func testRequestRoundTrip() {
        let message = PastTunnel.encode(ask)
        XCTAssertTrue(PastTunnel.isRequest(message))
        XCTAssertEqual(PastTunnel.decodeRequest(message), ask)
    }

    func testOtherMessagesAreNotTakenForIt() throws {
        XCTAssertFalse(PastTunnel.isRequest(SupportState.request))
        XCTAssertNil(PastTunnel.decodeRequest(SupportState.request))
        // Reload options are a property list.
        let options = try PropertyListSerialization.data(fromPropertyList: ["configContent": "{}"], format: .binary, options: 0)
        XCTAssertFalse(PastTunnel.isRequest(options))
        XCTAssertFalse(PastTunnel.isRequest(Data()))
        // The mark with something that is not a request after it.
        XCTAssertNil(PastTunnel.decodeRequest(PastTunnel.mark + Data("not json".utf8)))
        // And the request is not taken for the support request.
        XCTAssertNotEqual(PastTunnel.encode(ask), SupportState.request)
    }

    func testAnswerComesBackAsTheOtherRequestsGiveTheirs() {
        let body = Data("3\nspread=120\n".utf8)
        let data = PastTunnel.encode(PastTunnel.Answer(status: 200, headers: ["X-Vpn4tv-Gen": "3", "content-type": "text/plain"], body: body))
        let response = PastTunnel.decodeAnswer(data)
        XCTAssertEqual(response?.status, 200)
        XCTAssertEqual(response?.header("x-vpn4tv-gen"), "3")
        XCTAssertEqual(response?.header("Content-Type"), "text/plain")
        XCTAssertEqual(response?.body, body)
        XCTAssertEqual(response?.isSuccess, true)
    }

    func testNoAnswerIsNil() {
        XCTAssertNil(PastTunnel.decodeAnswer(nil))
        XCTAssertNil(PastTunnel.decodeAnswer(Data()))
        XCTAssertNil(PastTunnel.decodeAnswer(Data("an error text".utf8)))
    }

    func testExtensionMakesTheRequestAndAnswers() async {
        var asked: [(String, [String: String], TimeInterval)] = []
        let data = await PastTunnel.serve(PastTunnel.encode(ask)) { url, headers, timeout in
            asked.append((url, headers, timeout))
            return InfraAnchor.Response(status: 404, headers: ["server": "nginx"], body: Data("no such key".utf8))
        }
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(asked.first?.0, "https://api.vpn4tv.com/gen")
        XCTAssertEqual(asked.first?.1, ["User-Agent": "VPN4TV-Apple/test"])
        XCTAssertEqual(asked.first?.2, 5)
        // The server's own error is an answer.
        let response = PastTunnel.decodeAnswer(data)
        XCTAssertEqual(response?.status, 404)
        XCTAssertEqual(response?.body, Data("no such key".utf8))
        XCTAssertEqual(response?.isSuccess, false)
    }

    func testExtensionBoundsTheWait() async {
        var waits: [TimeInterval] = []
        for timeout in [0, 5, 600] as [TimeInterval] {
            let message = PastTunnel.encode(.init(url: "https://bell.a4e.ar/gen", headers: [:], timeout: timeout))
            _ = await PastTunnel.serve(message) { _, _, wait in
                waits.append(wait)
                return InfraAnchor.Response(status: 200, headers: [:], body: Data())
            }
        }
        XCTAssertEqual(waits, [1, 5, PastTunnel.maximumWait])
    }

    func testExtensionCarriesNothingElse() async {
        var asked = 0
        let get: (String, [String: String], TimeInterval) async throws -> InfraAnchor.Response = { _, _, _ in
            asked += 1
            return InfraAnchor.Response(status: 200, headers: [:], body: Data(count: PastTunnel.maximumBody + 1))
        }
        // A body over the limit.
        let big = await PastTunnel.serve(PastTunnel.encode(ask), get: get)
        XCTAssertTrue(big.isEmpty)
        XCTAssertEqual(asked, 1)
        // Not http(s), not a link, not a request: never asked.
        for url in ["file:///etc/hosts", "ftp://example.com/key", "no link"] {
            let data = await PastTunnel.serve(PastTunnel.encode(.init(url: url, headers: [:], timeout: 5)), get: get)
            XCTAssertTrue(data.isEmpty, url)
        }
        let stray = await PastTunnel.serve(SupportState.request, get: get)
        XCTAssertTrue(stray.isEmpty)
        XCTAssertEqual(asked, 1)
        // A failure on the way.
        let failed = await PastTunnel.serve(PastTunnel.encode(ask)) { _, _, _ in throw URLError(.timedOut) }
        XCTAssertTrue(failed.isEmpty)
    }

    func testOurServerThenItsMirrorEachOnce() async {
        var asked: [String] = []
        // The server does not answer past the tunnel, the mirror does.
        let fromMirror = await PastTunnel.fetchWithMirror("https://api.vpn4tv.com/configs/1/abc", timeout: 5) { url, _, _ in
            asked.append(url)
            return url.contains("bell.a4e.ar") ? InfraAnchor.Response(status: 200, headers: [:], body: Data("key".utf8)) : nil
        }
        XCTAssertEqual(asked, ["https://api.vpn4tv.com/configs/1/abc", "https://bell.a4e.ar/configs/1/abc"])
        XCTAssertEqual(fromMirror?.body, Data("key".utf8))

        // The first answer with a 2xx ends it.
        asked = []
        _ = await PastTunnel.fetchWithMirror("https://api.vpn4tv.com/gen", timeout: 5) { url, _, _ in
            asked.append(url)
            return InfraAnchor.Response(status: 200, headers: [:], body: Data())
        }
        XCTAssertEqual(asked, ["https://api.vpn4tv.com/gen"])

        // An error status is no key: the mirror is asked, and with none from it there is none.
        asked = []
        let none = await PastTunnel.fetchWithMirror("https://api.vpn4tv.com/gen", timeout: 5) { url, _, _ in
            asked.append(url)
            return InfraAnchor.Response(status: 502, headers: [:], body: Data())
        }
        XCTAssertNil(none)
        XCTAssertEqual(asked.count, 2)

        // A key of another service has no mirror.
        asked = []
        _ = await PastTunnel.fetchWithMirror("https://example.com/sub", timeout: 5) { url, _, _ in
            asked.append(url)
            return nil
        }
        XCTAssertEqual(asked, ["https://example.com/sub"])
    }

    func testNothingToGoPastFromTheExtension() async {
        PastTunnel.inExtension = true
        defer { PastTunnel.inExtension = false }
        let response = await PastTunnel.fetch("https://api.vpn4tv.com/gen", timeout: 1)
        XCTAssertNil(response)
    }
}
