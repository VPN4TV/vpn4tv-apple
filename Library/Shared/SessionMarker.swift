import Foundation
import os

// VPN4TV: the tunnel session's marker, Working/session.json. The extension
// writes it at the start of the tunnel, with the step it is at and its memory
// figures every 30 s (phys_footprint, os_proc_available_memory and their
// worst values), and a stop in order moves it to last-session.json. A marker
// still there at the next start, or at an app launch with the tunnel down and
// the marker quiet, means the extension ended without a stop: the system
// killed it (jetsam, most likely for memory: no crash report of ours can see
// a SIGKILL) or it crashed. It is renamed session-unclean-<start>.json and
// ReportUploader sends it as an exit-unclean report, unless a crash report of
// that time explains it. A marker from another build (an app update kills the
// extension) or from before a reboot (a power cut on an Apple TV) is dropped.
public final class SessionMarker: @unchecked Sendable {
    public struct Record: Codable {
        public var build: String
        public var bootTime: Int
        public var startedAt: Date
        public var lastAlive: Date
        /// "start:<step>", "reload:<step>", "running" or "stopping".
        public var phase: String
        public var bridges: String
        public var footprint: UInt64 = 0
        public var footprintPeak: UInt64 = 0
        /// os_proc_available_memory: what the extension may still take
        /// before the system kills it. Not on macOS.
        public var available: UInt64?
        public var availableMin: UInt64?
    }

    static let fileName = "session.json"
    static let lastFileName = "last-session.json"
    static let uncleanPrefix = "session-unclean-"
    private static let sampleInterval: TimeInterval = 30
    /// A footprint line goes to the core's log when it moved this much, or
    /// after `logInterval`: the log keeps 3000 lines.
    private static let logStep: UInt64 = 1 << 20
    private static let logInterval: TimeInterval = 600
    private static let logger = Logger(category: "SessionMarker")

    /// The extension's session.
    public static let shared = SessionMarker()

    private let lock = NSLock()
    private var directory: URL?
    private var record: Record?
    private var timer: DispatchSourceTimer?
    private var lastLogged: (footprint: UInt64, at: Date)?
    private var log: ((Int32, String) -> Void)?

    /// Extension, at a start of the tunnel: a marker an earlier session left
    /// is kept for its report, and this session's is written; the memory is
    /// sampled from now on. `log` hears a line for the core's log (libbox
    /// level, text).
    public func begin(directory: URL, bridges: String, log: @escaping (Int32, String) -> Void) {
        // For the hang report, which must not ask the core.
        CrashUpload.readCoreVersion()
        Self.claimLeftover(in: directory, quietFor: 0)
        let now = Date()
        lock.lock()
        self.directory = directory
        self.log = log
        lastLogged = nil
        let record = Record(
            build: CrashUpload.build,
            bootTime: Self.bootTime,
            startedAt: now,
            lastAlive: now,
            phase: "start",
            bridges: bridges
        )
        self.record = record
        Self.write(record, to: directory.appendingPathComponent(Self.fileName))
        self.timer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now(), repeating: Self.sampleInterval, leeway: .seconds(5))
        timer.setEventHandler { [weak self] in self?.sample() }
        self.timer = timer
        lock.unlock()
        timer.resume()
    }

    public func setPhase(_ phase: String) {
        update { $0.phase = phase }
    }

    /// A memory line now: a start clears the core's log.
    public func logMemoryNow() {
        lock.lock()
        lastLogged = nil
        lock.unlock()
        DispatchQueue.global(qos: .utility).async { [weak self] in self?.sample() }
    }

    public func setBridges(_ bridges: String) {
        update { $0.bridges = bridges }
    }

    /// The bridges of the session under way, for the hang report.
    public var bridges: String? {
        lock.lock()
        defer { lock.unlock() }
        return record?.bridges
    }

    /// Extension: the session ended in order (a stop, a failed start). Its
    /// marker becomes last-session.json, which the crash reports of a later
    /// time read their bridges and memory from.
    public func end() {
        // The file is written under the lock throughout: no write of an
        // earlier state may land after this one, nor a session.json after
        // its removal (a false exit-unclean at the next start).
        lock.lock()
        defer { lock.unlock() }
        timer?.cancel()
        timer = nil
        log = nil
        guard var record, let directory else {
            return
        }
        self.record = nil
        record.lastAlive = Date()
        Self.write(record, to: directory.appendingPathComponent(Self.lastFileName))
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(Self.fileName))
    }

    /// The memory line of the session under way, for the hang report:
    /// "footprint 23.1 MB (peak 31.2 MB), available 12.0 MB (min 8.1 MB)".
    public func summary() -> String {
        lock.lock()
        let record = record
        lock.unlock()
        guard let record else {
            return MemoryProbe.footprint().map { "footprint " + MemoryProbe.megabytes($0) } ?? ""
        }
        return Self.describe(record)
    }

    static func describe(_ record: Record) -> String {
        var line = "footprint \(MemoryProbe.megabytes(record.footprint)) (peak \(MemoryProbe.megabytes(record.footprintPeak)))"
        if let available = record.available {
            line += ", available \(MemoryProbe.megabytes(available))"
            if let min = record.availableMin { line += " (min \(MemoryProbe.megabytes(min)))" }
        }
        return line
    }

    private func update(_ change: (inout Record) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard var record, let directory else {
            return
        }
        change(&record)
        self.record = record
        Self.write(record, to: directory.appendingPathComponent(Self.fileName))
    }

    private func sample() {
        guard let footprint = MemoryProbe.footprint() else { return }
        let available = MemoryProbe.available()
        let now = Date()
        var line: String?
        lock.lock()
        guard var record, let directory else {
            lock.unlock()
            return
        }
        record.lastAlive = now
        record.footprint = footprint
        record.footprintPeak = max(record.footprintPeak, footprint)
        if let available {
            record.available = available
            record.availableMin = min(record.availableMin ?? available, available)
        }
        self.record = record
        if let last = lastLogged,
           (footprint > last.footprint ? footprint - last.footprint : last.footprint - footprint) < Self.logStep,
           now.timeIntervalSince(last.at) < Self.logInterval
        {
            line = nil
        } else {
            lastLogged = (footprint, now)
            line = "memory: " + Self.describe(record)
        }
        let log = log
        Self.write(record, to: directory.appendingPathComponent(Self.fileName))
        lock.unlock()
        if let line {
            Self.logger.info("\(line, privacy: .public)")
            // libbox log level 4: info.
            log?(4, "INFO " + line)
        }
    }

    // MARK: - Leftovers

    /// A marker left by a session that did not end in order becomes
    /// session-unclean-<start>.json for ReportUploader. The app passes how
    /// long the marker must have been quiet (`quietFor`): with the tunnel
    /// down it is a leftover, but a marker refreshed lately may belong to an
    /// extension still alive. Blocking.
    public static func claimLeftover(in directory: URL, quietFor: TimeInterval) {
        let url = directory.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        guard let data = try? Data(contentsOf: url), let record = try? decoder.decode(Record.self, from: data) else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        // An app update or a reboot ended that extension: not ours to report.
        if record.build != CrashUpload.build || abs(record.bootTime - bootTime) > 60 {
            try? FileManager.default.removeItem(at: url)
            return
        }
        if quietFor > 0, Date().timeIntervalSince(record.lastAlive) < quietFor {
            return
        }
        let claimed = directory.appendingPathComponent("\(uncleanPrefix)\(Int(record.startedAt.timeIntervalSince1970)).json")
        // One process gets it: a rename is atomic.
        if rename(url.path, claimed.path) == 0 {
            logger.warning("the session started \(record.startedAt, privacy: .public) ended without a stop at \(record.phase, privacy: .public)")
            EndNotice.vanished()
        }
    }

    static func read(_ url: URL) -> Record? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(Record.self, from: data)
    }

    private static func write(_ record: Record, to url: URL) {
        guard let data = try? encoder.encode(record) else { return }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            logger.warning("write \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// kern.boottime, seconds: tells a reboot from a kill.
    static let bootTime: Int = {
        var boot = timeval()
        var size = MemoryLayout<timeval>.stride
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &boot, &size, nil, 0) == 0 else { return 0 }
        return Int(boot.tv_sec)
    }()
}

/// VPN4TV: the process's memory as the system counts it for its limit
/// (phys_footprint, which jetsam compares with the extension's 50 MB), and
/// what it may still take (os_proc_available_memory, iOS and tvOS).
public enum MemoryProbe {
    public static func footprint() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return info.phys_footprint
    }

    public static func available() -> UInt64? {
        #if os(macOS)
            return nil
        #else
            let available = os_proc_available_memory()
            return available > 0 ? UInt64(available) : nil
        #endif
    }

    public static func megabytes(_ bytes: UInt64) -> String {
        String(format: "%.1f MB", Double(bytes) / 1_048_576)
    }
}
