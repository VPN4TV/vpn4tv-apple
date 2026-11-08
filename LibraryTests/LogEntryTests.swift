@testable import Library
import XCTest

/// VPN4TV: a log line as the log screen shows, searches and shares it
/// (LogEntry.text): the time the app got it, then the core's message without
/// its ANSI colour codes.
final class LogEntryTests: XCTestCase {
    private static func clock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }

    func testTextIsTheTimeAndTheMessageWithoutColorCodes() {
        let date = Date(timeIntervalSince1970: 1_762_600_000)
        let entry = LogEntry(level: 4, message: "\u{1B}[36mINFO\u{1B}[0m[0012] router: updated default interface en0, index 11", date: date)
        XCTAssertEqual(entry.date, date)
        XCTAssertEqual(entry.text, Self.clock(date) + " INFO[0012] router: updated default interface en0, index 11")
    }

    func testConnectionColorsAreRemovedToo() {
        // The core colours a connection's id with a 256-colour code.
        let message = "\u{1B}[33mWARN\u{1B}[0m[0031] [\u{1B}[38;5;123m1972903095\u{1B}[0m 740ms] outbound/vless[proxy]: i/o timeout"
        XCTAssertEqual(LogEntry.withoutColorCodes(message), "WARN[0031] [1972903095 740ms] outbound/vless[proxy]: i/o timeout")
    }

    func testPlainMessageStaysAsItIs() {
        XCTAssertEqual(LogEntry.withoutColorCodes("sing-box started (1.666s)"), "sing-box started (1.666s)")
    }

    func testClockTimeIsTwentyFourHourLocalTime() {
        for offset in stride(from: 0, to: 86400, by: 3607) {
            let date = Date(timeIntervalSince1970: 1_762_560_000 + TimeInterval(offset))
            XCTAssertEqual(LogEntry.clockTime(date), Self.clock(date))
        }
    }

    func testEntryWithoutDateIsStampedNow() {
        let before = Date()
        let entry = LogEntry(level: 2, message: "ERROR[0001] boom")
        XCTAssertGreaterThanOrEqual(entry.date.timeIntervalSince1970, before.timeIntervalSince1970.rounded(.down))
        XCTAssertTrue(entry.text.hasSuffix(" ERROR[0001] boom"))
    }
}
