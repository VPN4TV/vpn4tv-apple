import Foundation
import os

// VPN4TV: the tunnel session's warnings and errors on the device's storage, so
// that Send to support still says how the last session went and ended after
// the extension that ran it is gone (Android's SessionJournal, 5.7.0). The
// extension's memory goes with it: on an iPhone or an Apple TV a VPN that is
// off has no extension, and the log a report carries is the running one's.
// Why, on Android: report 4DRZGU of 2026-11-25 (a TV box, the app up for 0
// minutes after a restart) had no journal and no notes of the run that had
// gone wrong.
//
// Working/run.txt is this session's record, written by the extension: at the
// start, when the VPN is up, at the stop, and every minute in between when
// something new came. It holds the core's kept lines (libbox KeptLines: the
// newest 150 warnings and errors, and the extension's own lines whatever their
// level) and the xray bridge's (XrayProblems), as the Logs screen would show
// them: without the sites (LogPrivacy) and, for xray, without names and
// addresses. At the next start it becomes previous-run.txt with how the
// session ended: the VPN stopped, the extension gone with the VPN on (the
// system, its memory limit or a crash), or the device restarted since. A
// report with the VPN down takes run.txt itself, the last session. The macOS
// system extension's files are out of the app's reach: the running extension
// gives the previous session with its other lines (SupportState), and a
// report with the VPN down goes without it.
public final class RunJournal: @unchecked Sendable {
    static let runFileName = "run.txt"
    static let previousFileName = "previous-run.txt"
    static let writeInterval: TimeInterval = 60
    /// The report's header over the record, inside app.txt (the analyzer splits on "===== name =====" lines).
    public static let header = "—— the VPN's previous session, as the device's storage kept it ——"

    // The record's first lines, read back at the next start.
    private static let begun = "session began: "
    private static let written = "written: "
    private static let boot = "device up since: "
    private static let vpnPrefix = "vpn: "
    static let coreHeader = "— the core's warnings and errors and the extension's own lines, newest last —"
    static let xrayHeader = "— the xray bridge's warnings and errors —"

    private static let logger = Logger(category: "RunJournal")

    /// The extension's session.
    public static let shared = RunJournal()

    private let lock = NSLock()
    private var directory: URL?
    private var began = Date()
    private var vpn = ""
    private var read: (() -> (kept: String, xray: String))?
    private var timer: DispatchSourceTimer?
    private var lastRead: (kept: String, xray: String)?

    /// Extension, at a start of the tunnel: the record an earlier session left
    /// becomes the previous one, with how it ended, and this session's is
    /// written. `read` gives the core's kept lines and xray's, as they come.
    public func begin(
        directory: URL,
        now: Date = Date(),
        bootTime: Int? = nil,
        read: @escaping () -> (kept: String, xray: String)
    ) {
        Self.rotate(in: directory, now: now, bootTime: bootTime ?? SessionMarker.bootTime)
        lock.lock()
        self.directory = directory
        began = now
        vpn = "starting at \(Self.stamp(now))"
        self.read = read
        lastRead = nil
        timer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + Self.writeInterval, repeating: Self.writeInterval, leeway: .seconds(10))
        timer.setEventHandler { [weak self] in self?.write(onlyIfNew: true) }
        self.timer = timer
        lock.unlock()
        timer.resume()
        write(onlyIfNew: false)
    }

    /// Extension: the VPN is up.
    public func started(now: Date = Date()) {
        lock.lock()
        let begun = directory != nil
        vpn = "on, started at \(Self.stamp(now))"
        lock.unlock()
        if begun { write(onlyIfNew: false) }
    }

    /// Extension: the session ended in order (`how`: "stopped (the user)",
    /// "the start failed: …"). Written at once, with the lines as they are now.
    public func end(_ how: String, now: Date = Date()) {
        lock.lock()
        guard directory != nil else {
            lock.unlock()
            return
        }
        vpn = "off, \(Self.oneLine(how, max: 300)) at \(Self.stamp(now))"
        timer?.cancel()
        timer = nil
        lock.unlock()
        write(onlyIfNew: false)
        lock.lock()
        directory = nil
        read = nil
        lock.unlock()
    }

    private func write(onlyIfNew: Bool) {
        lock.lock()
        let read = read
        lock.unlock()
        // Outside the lock: it asks the core.
        let lines = read?() ?? (kept: "", xray: "")
        lock.lock()
        defer { lock.unlock() }
        guard let directory else { return }
        if onlyIfNew, let lastRead, lastRead.kept == lines.kept, lastRead.xray == lines.xray { return }
        lastRead = lines
        let text = Self.record(
            began: began, now: Date(), bootTime: SessionMarker.bootTime, vpn: vpn,
            kept: lines.kept, xray: lines.xray
        )
        do {
            try Data(text.utf8).write(to: directory.appendingPathComponent(Self.runFileName), options: .atomic)
        } catch {
            Self.logger.warning("the session's record not written: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The record as it goes to the storage.
    static func record(began: Date, now: Date, bootTime: Int, vpn: String, kept: String, xray: String) -> String {
        var lines = [
            "\(begun)\(stamp(began)), app \(Bundle.main.version) (\(CrashUpload.build)), extension process \(ProcessInfo.processInfo.processIdentifier)",
            "\(written)\(stamp(now)) (\(Int64(now.timeIntervalSince1970 * 1000)))",
            "\(boot)\(stamp(Date(timeIntervalSince1970: TimeInterval(bootTime)))) (\(bootTime))",
            "\(vpnPrefix)\(vpn)",
            coreHeader,
        ]
        let core = kept.split(separator: "\n", omittingEmptySubsequences: true).map { LogPrivacy.redactCoreLine(String($0)) }
        lines += core.isEmpty ? ["(none)"] : core
        let bridge = SupportState.xrayLines(xray)
        if !bridge.isEmpty {
            lines.append(xrayHeader)
            lines += bridge
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// At a start: run.txt becomes previous-run.txt with how its session ended.
    static func rotate(in directory: URL, now: Date, bootTime: Int) {
        let run = directory.appendingPathComponent(runFileName)
        guard let text = try? String(contentsOf: run, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init).filter { !$0.isEmpty }
        let previous = (lines + [ended(lines, now: now, bootTime: bootTime, until: "this start")]).joined(separator: "\n") + "\n"
        do {
            try Data(previous.utf8).write(to: directory.appendingPathComponent(previousFileName), options: .atomic)
        } catch {
            logger.warning("the last session's record not kept: \(error.localizedDescription, privacy: .public)")
        }
        try? FileManager.default.removeItem(at: run)
    }

    /// How the session of `lines` ended, as `until` (a start, a report) sees it.
    static func ended(_ lines: [String], now: Date, bootTime: Int, until: String) -> String {
        func number(_ prefix: String) -> Int64? {
            lines.first { $0.hasPrefix(prefix) }
                .flatMap { $0.split(separator: "(").last?.split(separator: ")").first }
                .flatMap { Int64($0) }
        }
        let state = lines.first { $0.hasPrefix(vpnPrefix) }.map { String($0.dropFirst(vpnPrefix.count)) } ?? ""
        let writtenAt = number(written).map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) }
        let recordedBoot = number(boot)
        let restarted = recordedBoot.map { abs(Int64(bootTime) - $0) > 60 } ?? false
        let off = state.hasPrefix("off")
        let starting = state.hasPrefix("starting")
        var text: String
        switch (off, restarted) {
        case (true, true): text = "the VPN was off; the device restarted since."
        case (true, false): text = "the VPN was off."
        case (false, true): text = starting ? "the device restarted during the VPN's start." : "the device restarted with the VPN on."
        case (false, false):
            text = starting
                ? "the VPN extension ended during the start, without a stop (the system, its memory limit or a crash ended it)."
                : "the VPN extension ended with the VPN on, without a stop (the system, its memory limit or a crash ended it)."
        }
        // Not when it ended: the record is written after a change only, so a
        // quiet session that went on for hours ends at its last change (the
        // analyzer read Android's "stops at" as the moment of death).
        if !off, let writtenAt {
            text += " Nothing changed after \(stamp(writtenAt)); the extension ended at some moment between then and \(until), \(span(now.timeIntervalSince(writtenAt))) later."
        }
        return "— ended: \(text) —"
    }

    /// App, for Send to support: with the VPN up, the session before the one
    /// that runs; with it down, the last session (run.txt, which a start has
    /// not taken yet), else the one before. Empty when there is none.
    public static func previousSession(
        in directory: URL,
        tunnelUp: Bool,
        now: Date = Date(),
        bootTime: Int? = nil
    ) -> [String] {
        let bootTime = bootTime ?? SessionMarker.bootTime
        func lines(_ name: String) -> [String]? {
            (try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8))
                .map { $0.split(separator: "\n", omittingEmptySubsequences: true).map(String.init) }
        }
        if !tunnelUp, let last = lines(runFileName), !last.isEmpty {
            return last + [ended(last, now: now, bootTime: bootTime, until: "this report")]
        }
        return lines(previousFileName) ?? []
    }

    static func oneLine(_ text: String, max: Int) -> String {
        let line = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return line.count > max ? String(line.prefix(max)) + "…" : line
    }

    static func stamp(_ date: Date) -> String {
        stampFormatter.string(from: date)
    }

    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return formatter
    }()

    static func span(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, seconds) / 60)
        switch minutes {
        case ..<1: return "under a minute"
        case ..<120: return "\(minutes) min"
        case ..<(48 * 60): return "\(minutes / 60) h"
        default: return "\(minutes / (24 * 60)) days"
        }
    }

    /// For the tests.
    func reset() {
        lock.lock()
        timer?.cancel()
        timer = nil
        directory = nil
        read = nil
        lastRead = nil
        vpn = ""
        lock.unlock()
    }
}
