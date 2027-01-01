import XCTest

// VPN4TV: the tunnel checked on a real Apple TV, as the Mi Box runs for
// Android: connect, see the exit address change and traffic pass, reconnect,
// disconnect and see the direct address back. The test runner lives on the box,
// so its own requests go through the tunnel while it is up. Needs a
// subscription in the app and the VPN permission given once.
//
//   xcodebuild test -scheme SFT -only-testing:SFTUITests/VPN4TVDeviceTests \
//     -destination id=<UDID> -allowProvisioningUpdates DEVELOPMENT_TEAM=<your team>
//
// Results are printed as "VPN4TV-TEST ..." lines.
@MainActor
final class VPN4TVDeviceTests: VPN4TVDeviceTestCase {
    private let rounds = 3

    func testConnectTrafficReconnect() throws {
        try startDisconnected()
        let direct = try XCTUnwrap(waitExitAddress { _ in true }, "no direct address")
        report("direct address \(direct)")

        for round in 1 ... rounds {
            let started = Date()
            try toggle(to: "connected", timeout: 45)
            report("round \(round): connected in \(seconds(since: started)) s")
            attachScreenshot("round \(round) connected")

            // The routes come up a moment after the status.
            let tunneled = try XCTUnwrap(waitExitAddress { $0 != direct }, "round \(round): the exit address stayed direct")
            report("round \(round): exit address \(tunneled)")

            let probe = Self.fetch("https://www.youtube.com/generate_204")
            XCTAssertEqual(probe?.status, 204, "round \(round): youtube generate_204 through the tunnel")
            report("round \(round): youtube generate_204 \(probe.map { "\($0.status) in \(String(format: "%.2f", $0.seconds)) s" } ?? "failed")")

            if round == 1 {
                let bytes = 20_000_000
                if let download = Self.fetch("https://speed.cloudflare.com/__down?bytes=\(bytes)", timeout: 90), download.status == 200 {
                    let mbps = Double(download.body.count) * 8 / download.seconds / 1_000_000
                    report("download \(download.body.count / 1_000_000) MB in \(String(format: "%.1f", download.seconds)) s = \(String(format: "%.1f", mbps)) Mbit/s")
                } else {
                    report("download failed")
                }
            }

            let stopping = Date()
            try toggle(to: "disconnected", timeout: 30)
            report("round \(round): disconnected in \(seconds(since: stopping)) s")
            let back = waitExitAddress { $0 == direct }
            XCTAssertEqual(back, direct, "round \(round): the direct address did not come back")
        }
    }
}
