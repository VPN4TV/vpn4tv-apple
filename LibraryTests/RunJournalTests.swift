@testable import Library
import Foundation
import XCTest

/// The session's record on the storage and how the next start and a report
/// read it (Android's SessionJournalTest, 5.7.0).
final class RunJournalTests: XCTestCase {
    private var directory: URL!
    private let now = Date(timeIntervalSince1970: 1_795_700_000)
    private let boot = 1_795_699_000

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("run-journal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private var run: URL { directory.appendingPathComponent(RunJournal.runFileName) }
    private var previous: URL { directory.appendingPathComponent(RunJournal.previousFileName) }

    /// A record as a session wrote it, `ago` before `now`.
    private func record(vpn: String, kept: String = "", xray: String = "", ago: TimeInterval, boot: Int? = nil) throws {
        let text = RunJournal.record(
            began: now.addingTimeInterval(-ago - 600), now: now.addingTimeInterval(-ago), bootTime: boot ?? self.boot,
            vpn: vpn, kept: kept, xray: xray
        )
        try Data(text.utf8).write(to: run)
    }

    private func lines(_ url: URL) throws -> [String] {
        try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    func testAnExtensionGoneWithTheVpnOnIsThePreviousSessionWithHowItEnded() throws {
        try record(vpn: "on, started at 11-26 17:39:21", kept: "17:44:39 ERROR[0015] dial tcp 127.0.0.1:42890: i/o timeout\n", ago: 180)
        RunJournal.rotate(in: directory, now: now, bootTime: boot)
        let kept = try lines(previous)
        XCTAssertTrue(kept.contains("17:44:39 ERROR[0015] dial tcp 127.0.0.1:42890: i/o timeout"), kept.joined(separator: "\n"))
        let ended = try XCTUnwrap(kept.last)
        XCTAssertTrue(ended.hasPrefix("— ended: the VPN extension ended with the VPN on, without a stop"), ended)
        XCTAssertTrue(ended.contains("between then and this start, 3 min later"), ended)
        XCTAssertFalse(FileManager.default.fileExists(atPath: run.path))
    }

    func testADeviceRestartIsToldApart() throws {
        try record(vpn: "on, started at 11-26 17:39:21", ago: 1800, boot: boot - 3 * 3600)
        RunJournal.rotate(in: directory, now: now, bootTime: boot)
        XCTAssertTrue(try XCTUnwrap(lines(previous).last).hasPrefix("— ended: the device restarted with the VPN on."))
    }

    func testAStoppedSessionSaysSoWithoutGuessingWhenItEnded() throws {
        try record(vpn: "off, stopped (the user) at 11-26 17:43:04", ago: 600)
        RunJournal.rotate(in: directory, now: now, bootTime: boot)
        let kept = try lines(previous)
        XCTAssertEqual(kept.last, "— ended: the VPN was off. —")
        XCTAssertTrue(kept.contains("vpn: off, stopped (the user) at 11-26 17:43:04"))
    }

    func testAStartThatNeverEndedIsNamedSo() throws {
        try record(vpn: "starting at 11-26 17:39:00", ago: 60)
        RunJournal.rotate(in: directory, now: now, bootTime: boot)
        XCTAssertTrue(try XCTUnwrap(lines(previous).last).hasPrefix("— ended: the VPN extension ended during the start"))
    }

    func testAReportWithTheVpnDownTakesTheLastSessionAndWithItUpTheOneBefore() throws {
        try Data("vpn: on, started at 11-26 17:00:00\n— ended: the VPN was off. —\n".utf8).write(to: previous)
        try record(vpn: "on, started at 11-26 17:39:21", ago: 300)
        let down = RunJournal.previousSession(in: directory, tunnelUp: false, now: now, bootTime: boot)
        XCTAssertTrue(down.contains("vpn: on, started at 11-26 17:39:21"))
        XCTAssertTrue(try XCTUnwrap(down.last).contains("between then and this report, 5 min later"))
        let up = RunJournal.previousSession(in: directory, tunnelUp: true, now: now, bootTime: boot)
        XCTAssertEqual(up, ["vpn: on, started at 11-26 17:00:00", "— ended: the VPN was off. —"])
        try FileManager.default.removeItem(at: previous)
        try FileManager.default.removeItem(at: run)
        XCTAssertEqual(RunJournal.previousSession(in: directory, tunnelUp: false, now: now, bootTime: boot), [])
    }

    func testTheRecordKeepsNoSitesAndXrayNoNamesOrAddresses() {
        let text = RunJournal.record(
            began: now, now: now, bootTime: boot, vpn: "on, started at 11-26 17:39:21",
            kept: "17:44:39 ERROR connection: open connection to youtube.com:443 using outbound/vless[DE]: dial tcp 1.2.3.4:443: i/o timeout\n",
            xray: "17:39:31 [Warning] failed to handler mux client connection > tcp:www.youtube.com:443 via [2001:db8::1]:8443\n"
        )
        let lines = text.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines[3], "vpn: on, started at 11-26 17:39:21")
        XCTAssertEqual(lines[4], RunJournal.coreHeader)
        XCTAssertEqual(lines[5], "17:44:39 ERROR connection: open connection to … using outbound/vless[DE]: dial tcp 1.2.3.4:443: i/o timeout")
        XCTAssertEqual(lines[6], RunJournal.xrayHeader)
        XCTAssertEqual(lines[7], "xray: 17:39:31 [Warning] failed to handler mux client connection > tcp:<name>:443 via [<address>]:8443")
        XCTAssertFalse(text.contains("youtube"))

        let quiet = RunJournal.record(began: now, now: now, bootTime: boot, vpn: "on", kept: "", xray: "")
        XCTAssertTrue(quiet.hasSuffix("\(RunJournal.coreHeader)\n(none)\n"))
        XCTAssertFalse(quiet.contains(RunJournal.xrayHeader))
    }

    func testASessionWritesItsRecordFromStartToStop() throws {
        try record(vpn: "on, started at 11-26 17:39:21", ago: 60)
        let journal = RunJournal()
        defer { journal.reset() }
        let source = Lines()
        journal.begin(directory: directory, now: now, bootTime: boot) { (kept: source.kept, xray: "") }
        // The record of the session before became the previous one.
        XCTAssertTrue(try lines(previous).contains("vpn: on, started at 11-26 17:39:21"))
        XCTAssertTrue(try lines(run).contains { $0.hasPrefix("vpn: starting at ") })
        source.kept = "17:50:00 WARN a\n"
        journal.started()
        XCTAssertTrue(try lines(run).contains { $0.hasPrefix("vpn: on, started at ") })
        XCTAssertTrue(try lines(run).contains("17:50:00 WARN a"))
        source.kept = "17:50:00 WARN a\n17:51:00 ERROR (packet-tunnel) stopping, reason: NEProviderStopReason\n"
        journal.end("stopped (the user)\nsecond line")
        let last = try lines(run)
        XCTAssertTrue(last.contains { $0.hasPrefix("vpn: off, stopped (the user) second line at ") }, last.joined(separator: "\n"))
        XCTAssertTrue(last.contains("17:51:00 ERROR (packet-tunnel) stopping, reason: NEProviderStopReason"))
        // After its end the journal writes nothing more.
        source.kept = "never"
        journal.started()
        XCTAssertFalse(try String(contentsOf: run, encoding: .utf8).contains("never"))
    }

    private final class Lines: @unchecked Sendable {
        var kept = ""
    }
}
