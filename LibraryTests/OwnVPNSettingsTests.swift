@testable import Library
import XCTest

/// VPN4TV: the app drops only VPN settings of its own (ExtensionProfile.load),
/// whatever list the system gives it.
final class OwnVPNSettingsTests: XCTestCase {
    private let package = "com.vpn4tv.client"

    func testOurOwnIncludingAnEarlierWrongCase() {
        for id in ["com.vpn4tv.client.Extension", "com.vpn4tv.client.extension", "com.vpn4tv.client.TVExtension", "com.vpn4tv.client.macOSExtension"] {
            XCTAssertTrue(ExtensionProfile.isOwn(id, package: package), id)
        }
    }

    func testNobodyElses() {
        for id in ["com.liguangming.Shadowrocket.PacketTunnel", "com.wireguard.macos.network-extension", "su.ffg.happ.tunnel",
                   "com.vpn4tv.app.Extension", "com.vpn4tv.clientx.Extension", "com.vpn4tv.client", ""] {
            XCTAssertFalse(ExtensionProfile.isOwn(id, package: package), id)
        }
    }
}
