import Darwin
import XCTest

// VPN4TV: what the on-device tests share: the app's connect button and status,
// requests from the test runner (it lives on the box, so they go through the
// tunnel while it is up), raw TCP and UDP for the leak probes, and the report
// lines ("VPN4TV-TEST ...") the run script greps.
@MainActor
class VPN4TVDeviceTestCase: XCTestCase {
    let app = XCUIApplication()

    /// Launch arguments of every run: the home screen's status carries its
    /// language-independent key (`state()`) only under the tests, where
    /// VoiceOver does not read it after the status.
    static let launchArguments = ["-vpn4tv.ui_tests", "YES"]

    override func setUpWithError() throws {
        continueAfterFailure = false
        app.launchArguments = Self.launchArguments
        app.launch()
    }

    var status: XCUIElement {
        app.staticTexts["vpn4tv.status"]
    }

    func state() -> String {
        (status.value as? String) ?? ""
    }

    /// Waits for the home screen and leaves the tunnel down. A first launch
    /// shows the data notice first: Continue.
    func startDisconnected() throws {
        let notice = app.buttons["vpn4tv.dataNotice.continue"]
        if notice.waitForExistence(timeout: 5) {
            for _ in 0 ..< 8 where !notice.hasFocus {
                XCUIRemote.shared.press(.down)
            }
            XCUIRemote.shared.press(.select)
            report("data notice: Continue")
        }
        XCTAssertTrue(status.waitForExistence(timeout: 30), "no status on the home screen")
        if state() != "disconnected" {
            try toggle(to: "disconnected", timeout: 30)
        }
    }

    /// Brings the focus to the connect button and presses it, then waits for
    /// the status.
    func toggle(to wanted: String, timeout: TimeInterval) throws {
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
            XCTFail("the status stayed \(state()), wanted \(wanted)")
            throw StatusTimeout()
        }
    }

    struct StatusTimeout: Error {}

    func attachScreenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func report(_ line: String) {
        print("VPN4TV-TEST \(line)")
    }

    func seconds(since date: Date) -> String {
        String(format: "%.1f", Date().timeIntervalSince(date))
    }

    // MARK: - HTTP

    /// The exit address as an echo service sees it, retried for up to 20 s
    /// until `accept` takes it.
    func waitExitAddress(_ services: [String] = ["https://api.ipify.org", "https://ifconfig.me/ip"], _ accept: (String) -> Bool) -> String? {
        let deadline = Date().addingTimeInterval(20)
        var last: String?
        repeat {
            for url in services {
                if let text = Self.text(url) {
                    last = text
                    if accept(text) { return text }
                    break
                }
            }
            Thread.sleep(forTimeInterval: 1)
        } while Date() < deadline
        return accept(last ?? "") ? last : nil
    }

    struct Answer {
        let status: Int
        let body: Data
        let seconds: Double
    }

    /// The body of a 200 answer, trimmed, without quotes; nil otherwise.
    nonisolated static func text(_ url: String, timeout: TimeInterval = 8) -> String? {
        guard let answer = fetch(url, timeout: timeout), answer.status == 200,
              let text = String(data: answer.body, encoding: .utf8)?
              .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\""))),
              !text.isEmpty
        else { return nil }
        return text
    }

    /// A fresh session each time: nothing kept from before the tunnel changed.
    nonisolated static func fetch(_ url: String, timeout: TimeInterval = 15) -> Answer? {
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

    // MARK: - sockets

    /// A TCP connection to 127.0.0.1:port, or nil when nothing listens there.
    nonisolated static func connectLoopback(_ port: UInt16, timeout: Int32 = 300) -> Int32? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if result != 0, errno != EINPROGRESS {
            close(fd)
            return nil
        }
        var poller = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&poller, 1, timeout) == 1 else {
            close(fd)
            return nil
        }
        var error: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length)
        guard error == 0 else {
            close(fd)
            return nil
        }
        _ = fcntl(fd, F_SETFL, flags)
        var wait = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        return fd
    }

    nonisolated static func send(_ fd: Int32, _ bytes: [UInt8]) -> Bool {
        bytes.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, bytes.count, 0) } == bytes.count
    }

    /// Up to `count` bytes, whatever arrives before the 3 s receive timeout.
    nonisolated static func receive(_ fd: Int32, _ count: Int = 4096) -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: count)
        let read = buffer.withUnsafeMutableBytes { recv(fd, $0.baseAddress, count, 0) }
        return read > 0 ? Array(buffer.prefix(read)) : []
    }
}
