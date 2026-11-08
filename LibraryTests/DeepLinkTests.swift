@testable import Library
import Foundation
import XCTest

/// VPN4TV: the links of the widgets and the quick actions to the app's screens
/// share the vpn4tv:// scheme with the key links; neither may pass for the
/// other.
final class DeepLinkTests: XCTestCase {
    func testScreensAreRecognized() throws {
        XCTAssertEqual(VPN4TVDeepLink(try XCTUnwrap(URL(string: "vpn4tv://home"))), .home)
        XCTAssertEqual(VPN4TVDeepLink(try XCTUnwrap(URL(string: "vpn4tv://servers"))), .servers)
        XCTAssertEqual(VPN4TVDeepLink(try XCTUnwrap(URL(string: "vpn4tv://add-key"))), .addKey)
        XCTAssertEqual(VPN4TVDeepLink(try XCTUnwrap(URL(string: "vpn4tv://connect"))), .connect)
        XCTAssertEqual(VPN4TVDeepLink(try XCTUnwrap(URL(string: "VPN4TV://Servers/"))), .servers)
    }

    func testEveryScreenRoundTrips() {
        for link in VPN4TVDeepLink.allCases {
            XCTAssertEqual(VPN4TVDeepLink(link.url), link)
        }
    }

    func testKeyLinksAreNotScreens() throws {
        // vpn4tv://<base64url> of a subscription URL, as the bot sends it.
        let payload = Data("https://api.vpn4tv.com/sub/abc".utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let keyLink = "vpn4tv://\(payload)"
        XCTAssertNil(VPN4TVDeepLink(try XCTUnwrap(URL(string: keyLink))))
        XCTAssertNotNil(ProxyParser.decodeVpn4tvLink(keyLink))
    }

    func testScreenNamesAreNotKeys() {
        for link in VPN4TVDeepLink.allCases {
            XCTAssertNil(ProxyParser.decodeVpn4tvLink(link.url.absoluteString), link.rawValue)
        }
    }

    func testOtherLinksAreNotScreens() throws {
        XCTAssertNil(VPN4TVDeepLink(try XCTUnwrap(URL(string: "vpn4tv://home/extra"))))
        XCTAssertNil(VPN4TVDeepLink(try XCTUnwrap(URL(string: "vpn4tv://servers?server=FR10T"))))
        // Apple TV's Top Shelf card (VPN4TVConnectLink), not the widget's Connect.
        XCTAssertNil(VPN4TVDeepLink(try XCTUnwrap(URL(string: "vpn4tv://connect?server=FR10T"))))
        XCTAssertNil(VPN4TVDeepLink(try XCTUnwrap(URL(string: "vless://home"))))
        XCTAssertNil(VPN4TVDeepLink(try XCTUnwrap(URL(string: "vpn4tv://settings"))))
    }
}
