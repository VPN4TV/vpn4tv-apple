import XCTest

// VPN4TV: the tunnel checked on a real Apple TV, as the Mi Box runs for
// Android: connect, see the exit address change and traffic pass, reconnect,
// disconnect and see the direct address back. The test runner lives on the box,
// so its own requests go through the tunnel while it is up. Needs a
// subscription in the app and the VPN permission given once.
//
//   xcodebuild test -scheme SFT -only-testing:SFTUITests/VPN4TVDeviceTests \
//     -destination id=<UDID> -allowProvisioningUpdates DEVELOPMENT_TEAM=FKS24GQKG7
//
// Results are printed as "VPN4TV-TEST ..." lines.
@MainActor
final class VPN4TVDeviceTests: XCTestCase {
    private let app = XCUIApplication()
    private let rounds = 3

    override func setUpWithError() throws {
        continueAfterFailure = false
        app.launch()
    }

    func testConnectTrafficReconnect() throws {
        let status = app.staticTexts["vpn4tv.status"]
        XCTAssertTrue(status.waitForExistence(timeout: 30), "no status on the home screen")
        if state(status) != "disconnected" {
            try toggle(status, to: "disconnected", timeout: 30)
        }
        let direct = try XCTUnwrap(waitExitAddress { _ in true }, "no direct address")
        report("direct address \(direct)")

        for round in 1 ... rounds {
            let started = Date()
            try toggle(status, to: "connected", timeout: 45)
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
            try toggle(status, to: "disconnected", timeout: 30)
            report("round \(round): disconnected in \(seconds(since: stopping)) s")
            let back = waitExitAddress { $0 == direct }
            XCTAssertEqual(back, direct, "round \(round): the direct address did not come back")
        }
    }

    // MARK: - UI

    private func state(_ status: XCUIElement) -> String {
        (status.value as? String) ?? ""
    }

    /// Brings the focus to the connect button and presses it, then waits for
    /// the status.
    private func toggle(_ status: XCUIElement, to wanted: String, timeout: TimeInterval) throws {
        let button = app.buttons["vpn4tv.connect"]
        XCTAssertTrue(button.waitForExistence(timeout: 20), "no connect button")
        let enabled = NSPredicate(format: "isEnabled == true")
        wait(for: [expectation(for: enabled, evaluatedWith: button)], timeout: 30)
        for direction: XCUIRemote.Button in [.up, .up, .up, .down, .down, .down, .down, .left, .right] {
            if button.hasFocus { break }
            XCUIRemote.shared.press(direction)
        }
        XCTAssertTrue(button.hasFocus, "the focus never reached the connect button")
        XCUIRemote.shared.press(.select)
        let reached = NSPredicate(format: "value == %@", wanted)
        let result = XCTWaiter.wait(for: [expectation(for: reached, evaluatedWith: status)], timeout: timeout)
        if result != .completed {
            attachScreenshot("waiting for \(wanted)")
            XCTFail("the status stayed \(state(status)), wanted \(wanted)")
            throw StatusTimeout()
        }
    }

    private func attachScreenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func report(_ line: String) {
        print("VPN4TV-TEST \(line)")
    }

    private func seconds(since date: Date) -> String {
        String(format: "%.1f", Date().timeIntervalSince(date))
    }

    // MARK: - network

    /// The exit address as an echo service sees it, retried for up to 20 s
    /// until `accept` takes it.
    private func waitExitAddress(_ accept: (String) -> Bool) -> String? {
        let deadline = Date().addingTimeInterval(20)
        var last: String?
        repeat {
            for url in ["https://api.ipify.org", "https://ifconfig.me/ip"] {
                if let answer = Self.fetch(url, timeout: 8), answer.status == 200,
                   let text = String(data: answer.body, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !text.isEmpty
                {
                    last = text
                    if accept(text) { return text }
                    break
                }
            }
            Thread.sleep(forTimeInterval: 1)
        } while Date() < deadline
        return accept(last ?? "") ? last : nil
    }

    private struct StatusTimeout: Error {}

    private struct Answer {
        let status: Int
        let body: Data
        let seconds: Double
    }

    /// A fresh session each time: nothing kept from before the tunnel changed.
    private nonisolated static func fetch(_ url: String, timeout: TimeInterval = 15) -> Answer? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        final class Box: @unchecked Sendable { var answer: Answer? }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        let started = Date()
        var request = URLRequest(url: URL(string: url)!)
        request.setValue("VPN4TV-device-test", forHTTPHeaderField: "User-Agent")
        session.dataTask(with: request) { data, response, _ in
            if let http = response as? HTTPURLResponse {
                box.answer = Answer(status: http.statusCode, body: data ?? Data(), seconds: Date().timeIntervalSince(started))
            }
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + timeout + 2)
        return box.answer
    }
}
