import Foundation
import os

// VPN4TV: the reports the app and the extension keep go to bell.a4e.ar/crash
// (CrashUpload) by themselves, each once: at app launch and whenever the app
// comes to the foreground, and from the extension ten seconds after a start
// of the tunnel has settled, which catches a crash loop under on-demand on an
// Apple TV whose app is never opened (Android's consumeCrashLog, desktop's
// crashUpload.ts). Newest first, at most five a run, nothing older than 30
// days; a report is marked .uploaded only once the receiver took it.
//
// What each upload holds, in "===== name =====" parts (the desktop format,
// which the analyzer on bell reads):
// - every one: vpn4tv.json, the kind, the app and build, the client (iOS,
//   tvOS or macOS), the OS version, the model, the core version and, for the
//   extension's reports, its session (start, last step, bridges, the memory
//   figures);
// - crash, crash-native: the report's metadata.json (versions, the process,
//   the signal or exception), go.log (the Go crash: goroutine stacks) and
//   native.log (the PLCrashReporter report: threads, stacks, binary images);
// - oom: the core's metadata.json (memory and heap figures, goroutines);
// - exit-unclean: the session marker of an extension that ended without a
//   stop (SessionMarker);
// - user-report (Send to support): the last lines of the log, with keys,
//   passwords, UUIDs, link paths and the device ID taken out; app.txt, as
//   Android's: the running extension's xray lines and bridge check
//   (SupportState) and the previous session from the storage (RunJournal),
//   scrubbed the same way; and the newest report of the last 7 days as above.
// Never configuration.json (the profile with its keys), connections.json or
// an OOM report's go.log (the destinations of the traffic), its binary pprof
// profiles or cmdline: those stay on the device (Settings > Diagnostics).
public enum ReportUploader {
    private static let logger = Logger(category: "ReportUploader")
    static let uploadedMarker = ReportArchive.uploadedMarkerFileName
    static let uploadingMarker = ReportArchive.uploadingMarkerFileName
    static let maxPerRun = 5
    static let maxAge: TimeInterval = 30 * 86400
    /// A claim older than this belongs to a process that died uploading.
    static let staleClaim: TimeInterval = 120
    /// The parts of a report's files that go: the analyzer's limits, not ours.
    static let maxGoLog = 1_000_000
    static let maxNativeLog = 300_000

    private struct Pending {
        let url: URL
        let date: Date
        let oom: Bool
    }

    // MARK: - The person's choice

    private static let automaticUploadsKey = "vpn4tv.reports.automaticUploads"

    /// VPN4TV: Settings › Data and privacy › «Отправлять отчёты о сбоях»
    /// (App Review 5.1.1(ii): a way to withdraw consent), on unless turned
    /// off. Off: the crash, OOM, exit-unclean and hang reports stay on the
    /// device (Settings › Diagnostics lists the ones kept) and nothing goes by
    /// itself; Send to support (sendUserReport) works as before. In the App
    /// Group's defaults, which the tunnel extension reads before each upload,
    /// from any thread, the watchdog's too (no database, no Swift concurrency).
    /// The Mac's system extension runs as root and has defaults of its own: the
    /// choice comes to it with the start options and by a message (adopt).
    public static var automaticUploadsEnabled: Bool {
        get { UserDefaults(suiteName: FilePath.groupName)?.object(forKey: automaticUploadsKey) as? Bool ?? true }
        set { UserDefaults(suiteName: FilePath.groupName)?.set(newValue, forKey: automaticUploadsKey) }
    }

    /// The start option with the choice, for the system extension.
    static let automaticUploadsOption = "vpn4tvReports"

    /// App: the message that tells a running system extension of it.
    static func automaticUploadsMessage(_ on: Bool) -> Data { Data("vpn4tv:reports-\(on ? "on" : "off")".utf8) }

    /// App: the person has chosen. A running system extension hears of it at once.
    public static func chooseAutomaticUploads(_ on: Bool) async {
        automaticUploadsEnabled = on
        guard Variant.useSystemExtension, let tunnel = try? await ExtensionProfile.load() else { return }
        _ = await tunnel.ask(automaticUploadsMessage(on), wait: 3)
    }

    /// System extension: what the start options or a message say. True when it was such a message.
    @discardableResult
    static func adopt(options: [String: NSObject]? = nil, message: Data? = nil) -> Bool {
        guard Variant.useSystemExtension else { return false }
        if let on = (options?[automaticUploadsOption] as? NSNumber)?.boolValue { automaticUploadsEnabled = on }
        for on in [true, false] where message == automaticUploadsMessage(on) {
            automaticUploadsEnabled = on
            return true
        }
        return false
    }

    // MARK: - Crash, OOM and exit-unclean reports

    /// Sends what is not sent yet: crash and OOM reports, then the
    /// exit-unclean reports of sessions the extension did not end. Blocking,
    /// off the main thread; app and extension may run it at the same time
    /// (each report is claimed with a file first). Nothing while the person
    /// has turned automatic reports off (automaticUploadsEnabled): they stay
    /// where they are, and go if it is turned on again within their 30 days.
    public static func uploadPending() {
        uploadPending { CrashUpload.uploadAndWait($0, kind: $1, report: $2, bridges: $3) }
    }

    /// Apart from the network, for the tests: `send` is the body, the kind,
    /// the report's name and the bridges, and says whether the receiver took it.
    static func uploadPending(send: (String, String, String, String?) -> Bool) {
        guard automaticUploadsEnabled else {
            logger.info("automatic reports are off (Settings › Data and privacy): nothing sent")
            return
        }
        CrashUpload.readCoreVersion()
        let fm = FileManager.default
        let crashes = reports(in: CrashReportArchive.crashReportsDirectory, oom: false)
        let ooms = reports(in: OOMReportArchive.reportsDirectory, oom: true)
        let sessions = sessionRecords()
        let cutoff = Date().addingTimeInterval(-maxAge)

        let pending = (crashes + ooms)
            .filter { $0.date > cutoff && !fm.fileExists(atPath: $0.url.appendingPathComponent(uploadedMarker).path) }
            .sorted { $0.date > $1.date }
            .prefix(maxPerRun)
        for report in pending {
            guard claim(report.url) else { continue }
            defer { try? fm.removeItem(at: report.url.appendingPathComponent(uploadingMarker)) }
            let (kind, body, bridges) = report.oom ? oomBody(report, sessions) : crashBody(report, sessions)
            guard let body else {
                // Nothing that may go: done with it.
                fm.createFile(atPath: report.url.appendingPathComponent(uploadedMarker).path, contents: nil)
                continue
            }
            if send(body, kind, report.url.lastPathComponent, bridges) {
                fm.createFile(atPath: report.url.appendingPathComponent(uploadedMarker).path, contents: nil)
            } else {
                // Offline or the receiver is down: the next run tries again.
                return
            }
        }

        // Sessions that ended without a stop. A crash report of that time
        // explains the end and has the session in its vpn4tv.json.
        for (url, record) in uncleanSessions() {
            let explained = crashes.contains {
                $0.date >= record.startedAt.addingTimeInterval(-5) && $0.date <= record.lastAlive.addingTimeInterval(120)
                    && CrashReportArchive.readMetadata(for: $0.url)?.source != "Application"
            }
            if explained || record.startedAt < cutoff {
                try? fm.removeItem(at: url)
                continue
            }
            let sending = url.appendingPathExtension("sending")
            guard rename(url.path, sending.path) == 0 else { continue }
            let reason = "phase=\(record.phase)"
            let body = part("vpn4tv.json", context(kind: "exit-unclean", process: "extension", extra: ["session": sessionInfo(record)]))
                + part("metadata.json", json([
                    "source": "NetworkExtension",
                    "exceptionName": "exit-unclean",
                    "exceptionReason": reason,
                    "appVersion": record.build,
                    "coreVersion": CrashUpload.coreVersion,
                    "startedAt": iso(record.startedAt),
                    "crashedAt": iso(record.lastAlive),
                ]))
            if send(body, "exit-unclean", url.lastPathComponent, record.bridges) {
                try? fm.removeItem(at: sending)
            } else {
                _ = rename(sending.path, url.path)
                return
            }
        }
    }

    private static func reports(in directory: URL, oom: Bool) -> [Pending] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: .skipsHiddenFiles
        ) else {
            return []
        }
        return urls.compactMap { url in
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
            let date = ReportArchive.parseArtifactDate(for: url)
                ?? (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? .distantPast
            return Pending(url: url, date: date, oom: oom)
        }
    }

    /// One process uploads a report: the first to create its .uploading.
    private static func claim(_ reportURL: URL) -> Bool {
        let marker = reportURL.appendingPathComponent(uploadingMarker)
        if let created = (try? FileManager.default.attributesOfItem(atPath: marker.path))?[.creationDate] as? Date,
           Date().timeIntervalSince(created) > staleClaim
        {
            try? FileManager.default.removeItem(at: marker)
        }
        let fd = open(marker.path, O_CREAT | O_EXCL | O_WRONLY, 0o644)
        guard fd >= 0 else { return false }
        close(fd)
        return true
    }

    private static func crashBody(_ report: Pending, _ sessions: [SessionMarker.Record]) -> (String, String?, String?) {
        let contents = CrashReportArchive.readContents(for: report.url)
        let goLog = trimmed(contents.goLog)
        let nativeLog = trimmed(contents.nativeLog)
        guard goLog != nil || nativeLog != nil else { return ("crash", nil, nil) }
        let kind = goLog != nil ? "crash" : "crash-native"
        var metadata = jsonObject(at: CrashReportArchive.metadataURL(for: report.url))
        // The analyzer on bell names a report without a Go headline from
        // exceptionName and exceptionReason: a native crash gives its signal.
        if metadata["exceptionName"] == nil {
            metadata["exceptionName"] = metadata["signalName"] ?? kind
            metadata["exceptionReason"] = metadata["signalCode"] ?? ""
        }
        var extra: [String: Any] = ["report": report.url.lastPathComponent]
        if let origin = metadata["deviceOrigin"] as? String { extra["origin"] = origin }
        var bridges: String?
        if metadata["source"] as? String == "NetworkExtension", let session = session(at: report.date, in: sessions) {
            extra["session"] = sessionInfo(session)
            bridges = session.bridges
        }
        var body = part("vpn4tv.json", context(kind: kind, process: (metadata["source"] as? String) == "Application" ? "app" : "extension", extra: extra))
            + part("metadata.json", json(metadata))
        if let goLog { body += part("go.log", String(goLog.prefix(maxGoLog))) }
        if let nativeLog { body += part("native.log", String(nativeLog.prefix(maxNativeLog))) }
        return (kind, body, bridges)
    }

    private static func oomBody(_ report: Pending, _ sessions: [SessionMarker.Record]) -> (String, String?, String?) {
        var metadata = jsonObject(at: OOMReportArchive.metadataURL(for: report.url))
        guard !metadata.isEmpty else { return ("oom", nil, nil) }
        metadata["exceptionName"] = "oom"
        metadata["exceptionReason"] = ""
        var extra: [String: Any] = [
            "report": report.url.lastPathComponent,
            // What stays on the device, for support to ask for.
            "keptOnDevice": OOMReportArchive.profileFiles(for: report.url).map(\.lastPathComponent),
        ]
        if let origin = metadata["deviceOrigin"] as? String { extra["origin"] = origin }
        var bridges: String?
        if let session = session(at: report.date, in: sessions) {
            extra["session"] = sessionInfo(session)
            bridges = session.bridges
        }
        let body = part("vpn4tv.json", context(kind: "oom", process: "extension", extra: extra))
            + part("metadata.json", json(metadata))
        return ("oom", body, bridges)
    }

    // MARK: - Sessions

    /// The extension's sessions the reports may belong to: those that ended
    /// without a stop, the last one that ended in order, and the one under way.
    private static func sessionRecords() -> [SessionMarker.Record] {
        let directory = FilePath.workingDirectory
        var records = uncleanSessions().map(\.record)
        for name in [SessionMarker.lastFileName, SessionMarker.fileName] {
            if let record = SessionMarker.read(directory.appendingPathComponent(name)) {
                records.append(record)
            }
        }
        return records
    }

    private static func uncleanSessions() -> [(url: URL, record: SessionMarker.Record)] {
        let directory = FilePath.workingDirectory
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        return names
            .filter { $0.hasPrefix(SessionMarker.uncleanPrefix) && $0.hasSuffix(".json") }
            .compactMap { name in
                let url = directory.appendingPathComponent(name)
                guard let record = SessionMarker.read(url) else {
                    try? FileManager.default.removeItem(at: url)
                    return nil
                }
                return (url, record)
            }
            .sorted { $0.record.startedAt > $1.record.startedAt }
    }

    /// The session a report of `date` came from: the newest one started before it.
    private static func session(at date: Date, in sessions: [SessionMarker.Record]) -> SessionMarker.Record? {
        sessions
            .filter { $0.startedAt <= date.addingTimeInterval(5) }
            .max { $0.startedAt < $1.startedAt }
    }

    private static func sessionInfo(_ record: SessionMarker.Record) -> [String: Any] {
        var info: [String: Any] = [
            "build": record.build,
            "startedAt": iso(record.startedAt),
            "lastAlive": iso(record.lastAlive),
            "phase": record.phase,
            "bridges": record.bridges,
            "footprintMB": megabytes(record.footprint),
            "footprintPeakMB": megabytes(record.footprintPeak),
        ]
        if let available = record.available { info["availableMB"] = megabytes(available) }
        if let min = record.availableMin { info["availableMinMB"] = megabytes(min) }
        return info
    }

    // MARK: - Hang

    /// The watchdog's native snapshot of every thread (hang-native).
    public static func hangNativeBody(_ nativeLog: String, kind: String, phase: String, memory: String) -> String {
        part("vpn4tv.json", context(kind: "hang-native", process: "extension", extra: ["phase": "\(kind):\(phase)", "memory": memory]))
            + part("metadata.json", json([
                "source": "NetworkExtension",
                "exceptionName": "hang-native",
                "exceptionReason": "\(kind):\(phase)",
                "appVersion": CrashUpload.build,
                "coreVersion": CrashUpload.coreVersion,
                "crashedAt": iso(Date()),
            ]))
            + part("native.log", String(nativeLog.prefix(maxNativeLog)))
    }

    // MARK: - Send to support

    /// What came of a report to support.
    public enum UserReport: Equatable, Sendable {
        case sent(code: String)
        /// Nobody could be reached: kept on the device, it goes by itself later (sendKept). The code is good all the same.
        case kept(code: String)
        case failed

        public var code: String? {
            switch self {
            case let .sent(code), let .kept(code): code
            case .failed: nil
            }
        }
    }

    /// Send to support: the last lines of the log (scrubbed), the session
    /// and the newest report of the last 7 days, under a short code the user
    /// gives to support (in X-Report and in the body). Kept on the device when
    /// the receiver could not be reached. Blocking, off the main thread.
    public static func sendUserReport(
        logLines: [String], hwid: String?, tunnel: String,
        state: [String] = [], previousSession: [String] = []
    ) -> UserReport {
        CrashUpload.readCoreVersion()
        let code = String((0 ..< 6).map { _ in codeAlphabet.randomElement()! })
        var extra: [String: Any] = ["code": code, "tunnel": tunnel, "logLines": logLines.count]
        let directory = FilePath.workingDirectory
        if let record = SessionMarker.read(directory.appendingPathComponent(SessionMarker.fileName))
            ?? SessionMarker.read(directory.appendingPathComponent(SessionMarker.lastFileName))
        {
            extra["session"] = sessionInfo(record)
        }
        var body = part("vpn4tv.json", context(kind: "user-report", process: "app", extra: extra))
            + part("metadata.json", json([
                "source": "Application",
                "exceptionName": "user-report",
                "exceptionReason": "",
                "appVersion": CrashUpload.build,
                "coreVersion": CrashUpload.coreVersion,
                "crashedAt": iso(Date()),
            ]))
        if let app = appText(state: state, previousSession: previousSession, hwid: hwid) {
            body += part("app.txt", app)
        }
        var log = logLines.compactMap { scrub($0, hwid: hwid) }.joined(separator: "\n")
        if log.utf8.count > 400_000 {
            log = String(log.suffix(400_000))
        }
        body += part("log.txt", log.isEmpty ? "(no log: the VPN is off or the log is empty)" : log)

        // The newest report, named so the analyzer does not count it twice.
        let cutoff = Date().addingTimeInterval(-7 * 86400)
        let newest = (reports(in: CrashReportArchive.crashReportsDirectory, oom: false) + reports(in: OOMReportArchive.reportsDirectory, oom: true))
            .filter { $0.date > cutoff }
            .max { $0.date < $1.date }
        if let newest {
            let name = newest.url.lastPathComponent
            if newest.oom {
                body += part("report \(name) oom metadata.json", json(jsonObject(at: OOMReportArchive.metadataURL(for: newest.url))))
            } else {
                body += part("report \(name) metadata.json", json(jsonObject(at: CrashReportArchive.metadataURL(for: newest.url))))
                let contents = CrashReportArchive.readContents(for: newest.url)
                if let goLog = trimmed(contents.goLog) { body += part("report \(name) go.log", String(goLog.prefix(500_000))) }
                if let nativeLog = trimmed(contents.nativeLog) { body += part("report \(name) native.log", String(nativeLog.prefix(maxNativeLog))) }
            }
        }
        let bridges = (extra["session"] as? [String: Any])?["bridges"] as? String
        if CrashUpload.uploadAndWait(body, kind: "user-report", report: code, bridges: bridges, timeout: 50) { return .sent(code: code) }
        guard keep(body, code, in: keptDirectory, now: Date()) else { return .failed }
        sendKeptLater()
        return .kept(code: code)
    }

    // MARK: - The reports that could not go at once

    static let mostKept = 3
    private static let keptFor: TimeInterval = 7 * 86400
    private static var keptDirectory: URL { FilePath.sharedDirectory.appendingPathComponent("support-reports", isDirectory: true) }

    /// The newest few: pressing the button over and over must not fill the device.
    static func keep(_ body: String, _ code: String, in directory: URL, now: Date) -> Bool {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent(code + ".txt")
            try Data(body.utf8).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
            for old in kept(in: directory).dropLast(mostKept) { try? FileManager.default.removeItem(at: old.url) }
            return true
        } catch {
            logger.warning("a report to support not kept: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// The oldest first.
    private static func kept(in directory: URL) -> [(url: URL, date: Date)] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { $0.pathExtension == "txt" }
            .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            .sorted { $0.date < $1.date }
    }

    private static let keptLock = NSLock()

    /// Sends what had to be kept, the oldest first; true when nothing is left. At every launch and return to the
    /// foreground, and for a while after one was kept. Blocking, off the main thread.
    @discardableResult
    public static func sendKept() -> Bool {
        sendKept(in: keptDirectory, now: Date()) { CrashUpload.uploadAndWait($0, kind: "user-report", report: $1, timeout: 50) }
    }

    static func sendKept(in directory: URL, now: Date, send: (_ body: String, _ code: String) -> Bool) -> Bool {
        guard keptLock.try() else { return false }
        defer { keptLock.unlock() }
        for (file, date) in kept(in: directory) {
            if now.timeIntervalSince(date) <= keptFor, let body = try? String(contentsOf: file, encoding: .utf8),
               !send(body, file.deletingPathExtension().lastPathComponent)
            {
                return false
            }
            try? FileManager.default.removeItem(at: file)
        }
        return true
    }

    /// The person was told to turn the VPN off or to wait: a try every half a minute for a quarter of an hour, while the app runs.
    private static func sendKeptLater(tries: Int = 30) {
        guard tries > 0 else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30) {
            if !sendKept() { sendKeptLater(tries: tries - 1) }
        }
    }

    /// app.txt, as Android's: the running extension's lines (xray's, the
    /// bridges' check), then the previous session as the storage kept it
    /// (RunJournal), under its header. Nil when there is neither.
    static func appText(state: [String], previousSession: [String], hwid: String?) -> String? {
        var lines = state.compactMap { scrub($0, hwid: hwid) }
        let previous = previousSession.compactMap { scrub($0, hwid: hwid) }
        if !previous.isEmpty {
            lines.append(RunJournal.header)
            lines += previous
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// Without 0/O and 1/I: read off a TV screen.
    private static let codeAlphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")

    private static let secretLine = try! NSRegularExpression(
        pattern: #""(password|uuid|private_key|pre_shared_key|secret|short_id|public_key|auth|token|psk|reserved|obfs-password|auth_str)"\s*:"#,
        options: [.caseInsensitive]
    )
    private static let keyURI = try! NSRegularExpression(
        pattern: #"\b(vless|vmess|trojan|ss|ssr|ssconf|hy2|hysteria2?|tuic|naive\+https|tt|wg|awg|amneziawg|vpn|olcrtc|vpn4tv)://\S+"#,
        options: [.caseInsensitive]
    )
    private static let linkPath = try! NSRegularExpression(pattern: #"\b(https?://[^/\s"']+)[^\s"']*"#, options: [.caseInsensitive])
    private static let uuid = try! NSRegularExpression(pattern: #"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b"#)
    private static let ansi = try! NSRegularExpression(pattern: "\u{1B}\\[[0-9;]*m")

    /// A log line as it may leave the device: nil when it carries a secret
    /// field; keys, UUIDs, the paths of links (subscription tokens) and the
    /// device ID taken out.
    static func scrub(_ line: String, hwid: String?) -> String? {
        let whole = NSRange(line.startIndex..., in: line)
        if secretLine.firstMatch(in: line, range: whole) != nil {
            return nil
        }
        var text = ansi.stringByReplacingMatches(in: line, range: whole, withTemplate: "")
        text = keyURI.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "<$1 key>")
        text = linkPath.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1/…")
        text = uuid.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "<uuid>")
        if let hwid, hwid.count >= 6 {
            text = text.replacingOccurrences(of: hwid, with: "<device id>")
        }
        return text
    }

    // MARK: - Body parts

    static func part(_ name: String, _ text: String) -> String {
        "===== \(name) =====\n\(text)\n\n"
    }

    /// vpn4tv.json: who sent it, from where.
    static func context(kind: String, process: String, extra: [String: Any] = [:]) -> String {
        var fields: [String: Any] = [
            "kind": kind,
            "client": CrashUpload.client,
            "app": Bundle.main.version,
            "build": CrashUpload.build,
            "os": CrashUpload.osVersion,
            "osBuild": ProcessInfo.processInfo.operatingSystemVersionString,
            "model": CrashUpload.model,
            "core": CrashUpload.coreVersion,
            "process": process,
        ]
        #if os(macOS)
            // The App Store's variant (an app extension) or our site's (a system extension).
            fields["variant"] = Variant.useSystemExtension ? "site" : "store"
        #endif
        fields.merge(extra) { _, new in new }
        return json(fields)
    }

    static func json(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func jsonObject(at url: URL) -> [String: Any] {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return [:]
        }
        return object
    }

    private static func trimmed(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    private static func megabytes(_ bytes: UInt64) -> Double {
        (Double(bytes) / 1_048_576 * 10).rounded() / 10
    }

    private static func iso(_ date: Date) -> String {
        isoFormatter.string(from: date)
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}
