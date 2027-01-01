@testable import Library
import XCTest

/// VPN4TV: the two addresses of one subscription.
final class InfraAnchorTests: XCTestCase {
    func testTheMirrorsSubscriptionIsKeptUnderTheMainAddress() {
        XCTAssertEqual(InfraAnchor.canonical("https://bell.a4e.ar/configs/12/abc?x=1"), "https://api.vpn4tv.com/configs/12/abc?x=1")
        XCTAssertEqual(InfraAnchor.canonical("HTTPS://Bell.a4e.ar/configs/12/AbC"), "https://api.vpn4tv.com/configs/12/AbC")
        // And back again on the way: the mirror is asked when the main one does not answer.
        XCTAssertEqual(InfraAnchor.mirror(InfraAnchor.canonical("https://bell.a4e.ar/configs/12/abc")), "https://bell.a4e.ar/configs/12/abc")
    }

    func testEverythingElseStaysAsItIs() {
        for link in ["https://api.vpn4tv.com/configs/12/abc", "https://bell.a4e.ar/vpn4tv-mac-update.json", "https://example.com/bell.a4e.ar/configs/1", "vless://id@bell.a4e.ar:443#a", ""] {
            XCTAssertEqual(InfraAnchor.canonical(link), link)
        }
    }
}
