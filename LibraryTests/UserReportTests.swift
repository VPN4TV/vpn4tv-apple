@testable import Library
import XCTest

/// What a report to support says of the device, and what becomes of one that cannot go at once.
final class UserReportTests: XCTestCase {
    func testAReportThatCannotGoIsKeptAndGoesLater() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(ReportUploader.sendKept(in: directory, now: now) { _, _ in XCTFail("nothing to send"); return false })
        for number in 1 ... 5 { XCTAssertTrue(ReportUploader.keep("report \(number)", "CODE\(number)", in: directory, now: now + Double(number))) }
        var sent: [String] = []
        XCTAssertFalse(ReportUploader.sendKept(in: directory, now: now + 60) { body, code in sent.append("\(code): \(body)"); return code == "CODE3" })
        XCTAssertEqual(sent, ["CODE3: report 3", "CODE4: report 4"], "the newest three, the oldest first, until one does not go")
        sent = []
        XCTAssertTrue(ReportUploader.sendKept(in: directory, now: now + 60) { _, code in sent.append(code); return true })
        XCTAssertEqual(sent, ["CODE4", "CODE5"])
        XCTAssertTrue(ReportUploader.sendKept(in: directory, now: now + 60) { _, _ in XCTFail("once"); return false })
        // After a week nobody waits for it any more.
        XCTAssertTrue(ReportUploader.keep("old", "CODE6", in: directory, now: now))
        XCTAssertTrue(ReportUploader.sendKept(in: directory, now: now + 8 * 86400) { _, _ in XCTFail("too old"); return false })
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }

    func testTheLastKeyDownloadsAreCountedNotRepeated() {
        let store = MirrorsTests.store(), start = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(KeyNotes.lines(store), [])
        for hour in 0 ..< 3 { KeyNotes.write("key: https://api.vpn4tv.com/… failed: no answer in 5 s", to: store, now: start + Double(hour) * 3600) }
        for number in 0 ..< 6 { KeyNotes.write("key: line \(number)", to: store, now: start + 10000) }
        let lines = KeyNotes.lines(store)
        XCTAssertEqual(lines.count, 1 + KeyNotes.most)
        XCTAssertFalse(lines.contains { $0.contains("no answer") }, "the newest six")
        KeyNotes.write("key: line 5", to: store, now: start + 13600)
        XCTAssertEqual(KeyNotes.lines(store).last, "  01-15 10:46:40 key: line 5 (2 times, the last at 01-15 11:46:40)")
    }

    func testTheStateOfTheDevice() async {
        XCTAssertEqual(ReportState.clock(Date(timeIntervalSince1970: 1_800_000_000)), "01-15 08:00:00")
        XCTAssertEqual(ReportState.span(59 * 60), "59 min")
        XCTAssertEqual(ReportState.span(26 * 3600 + 240), "26 h 4 min")
        let interfaces = ReportState.interfacesUp()
        XCTAssertTrue(interfaces.hasPrefix("interfaces up: "))
        XCTAssertNil(interfaces.range(of: #"(\d{1,3}\.){3}\d{1,3}|[0-9a-f]{1,4}::"#, options: .regularExpression), "no addresses: \(interfaces)")
        let path = ReportState.describe(await ReportState.path())
        XCTAssertFalse(path.isEmpty)
        XCTAssertNotEqual(path, "not told in time")
    }
}
