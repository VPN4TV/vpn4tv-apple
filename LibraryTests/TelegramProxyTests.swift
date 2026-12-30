@testable import Library
import Foundation
import XCTest

/// Port of the proxy's tests in PairingPollerTest.kt.
final class TelegramProxyTests: XCTestCase {
    private let webproxy = "tg://webproxy?server=proxy.example.com&secret=dd00000000000000000000000000000000"

    private func proxy(_ tg: String, from url: String = "https://api.example/poll?uuid=1&redeliver=1") throws -> TelegramProxy? {
        let answer = try JSONSerialization.jsonObject(with: Data(#"{"type":"timeout","tg":\#(tg)}"#.utf8))
        return try TelegramProxy(answer: XCTUnwrap(answer as? [String: Any]), url: url)
    }

    func testTheProxyIsTheOneTheAnswerNamesAndItsPageIsAtTheAddressThatAnswered() throws {
        let first = try XCTUnwrap(proxy(#"["\#(webproxy)","tg://proxy?server=192.0.2.10&port=443&secret=dd00"]"#))
        XCTAssertEqual(first.link, webproxy)
        XCTAssertEqual(first.page("1234567890"), "https://api.example/tg?c=1234567890")
        let mirrored = try XCTUnwrap(proxy(#"["\#(webproxy)"]"#, from: "https://bell.example/x/poll?uuid=1"))
        XCTAssertEqual(mirrored.page("1"), "https://bell.example/x/tg?c=1")
        XCTAssertNil(TelegramProxy(answer: ["type": "timeout"], url: "https://api.example/poll?uuid=1"))
    }

    func testNothingButAProxyForTelegramIsTakenFromTheServer() throws {
        XCTAssertEqual(
            try proxy(#"["https://t.me/webproxy?server=a","tg://resolve?domain=x",7,null,"tg://proxy?server=192.0.2.10"]"#)?.link,
            "tg://proxy?server=192.0.2.10"
        )
        for none in ["[]", #""\#(webproxy)""#, "{}", "null", #"["file:///etc/passwd"]"#, #"["tg://webproxy"]"#, #"[" \#(webproxy)"]"#, #"["tg://proxy?server=a b"]"#, #"["\#(webproxy)\n"]"#] {
            XCTAssertNil(try proxy(none), none)
        }
    }
}
