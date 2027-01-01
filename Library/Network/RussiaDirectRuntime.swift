import CryptoKit
import Foundation
import os

/// VPN4TV: what surrounds RussiaDirect at every start and reload of the
/// service in the extension (Android RussiaDirectRuntime.kt): whether the block
/// goes in, and what keeps a bad block from costing the user the VPN.
///
/// - The app decides and passes it in the start options
///   (ExtensionProfile.prepareStartOptions): off when the user sends
///   everything through the VPN and when our server turned it off for the
///   profile (x-vpn4tv-ru-direct: 0); plain BitTorrent goes direct then too.
///   Start options without it are a snapshot an earlier version saved, which
///   the system starts from (on demand, from Settings) after an update: that
///   means the default, on except in Ukrainian time zones.
/// - Off for the rest of the session after the crash guard or a failed start:
///   then the config is the base with the torrent rule alone.
/// - Crash guard. A start or reload with the block leaves a mark in the
///   extension's base directory, written before the start, until it has run
///   30 s or the service stops in order. A mark a later start finds means the
///   extension died with the block in (a Go panic, a jetsam kill, a start that
///   never returned): that session goes without it, and after two such
///   sessions in a row it stays off until the app version or the lists
///   change. A start the watchdog gave up on counts at once: the extension may
///   live on, and its own mark would not count. A mark from before the device
///   restarted does not count (Android report BSVV84, 2026-12-02: a TV
///   restarted by its user a minute after a start whose servers did not
///   answer lost the block for the next start).
/// - Before a config with the block reaches the core it goes once through
///   Libbox's checkConfig, cached by app version and the parts the block
///   touches. That catches what box.New refuses (an old DNS rule field the
///   block's DNS mode does not take, a file the core cannot read) without
///   dropping the tunnel. The block is blamed only if the config without it
///   passes the same check.
/// - A start or reload that fails with the block is retried without it
///   (ExtensionProvider.startService); the block then stays off for the session.
/// - The dns-ru self-check runs in the app (RussiaDirectDnsCheck): the
///   extension's own traffic does not go through its tunnel. It reads
///   state.json, written here after every start and reload, to know whether
///   dns-ru is in the running config, and passes a failure back in the start
///   options.
/// Libbox stays out of this file (the check comes in as a closure), so the
/// stand outside the project compiles it as is.
public final class RussiaDirectRuntime: @unchecked Sendable {
    public static let shared = RussiaDirectRuntime()

    /// Start option: "on", "user" (Everything through VPN) or "head" (our server turned it off).
    public static let optionState = "ruDirect"
    /// Start option: names our server keeps on the VPN, comma-separated.
    public static let optionExtra = "ruVpnExtra"
    /// Start option: dns-ru did not answer the app's self-check this session.
    public static let optionDnsFallback = "ruDirectDnsFallback"
    /// Folder in the extension's base directory (the App Group container but for the system extension).
    public static let directoryName = "ru-direct"
    public static let stateFileName = "state.json"
    /// The app's message for state.json, where it cannot read the file: the
    /// macOS system extension's. Not a property list, so never taken for
    /// reload options (ExtensionStartOptions).
    public static let stateRequest = Data("vpn4tv:running-state".utf8)

    private static let maxStrikes = 2
    private static let surviveSeconds: Double = 30
    private static let guardFileName = "guard.json"
    private static let checkedFileName = "checked"

    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "vpn4tv", category: "RussiaDirect")
    private let lock = NSLock()
    private var directory: URL?
    private var checkConfig: ((String) -> String?)?
    /// Why the block stays out until the next start of the tunnel, or nil.
    private var sessionOffReason: String?
    // Crash guard: whether the mark on disk is this process's own, and which
    // arming the 30 s timer belongs to.
    private var armedHere = false
    private var armToken = 0
    // What checkConfig said in this process, by key: the problem, or nil when
    // there is nothing to hold against the block. Only a pass is kept on disk;
    // a new process, maybe a new app version, asks again.
    private var checkVerdicts: [String: String?] = [:]

    /// App version and build; with the lists revision, the key of the crash guard and the check cache.
    var appVersion = "\(Bundle.main.version) (\(Bundle.main.versionNumber))"

    public struct Prepared {
        /// What to start.
        public let content: String
        /// Summary for the log line.
        public let state: String
        /// Log it as a warning: the block is degraded or off for a reason worth a look.
        public let warn: Bool
        /// The crash guard is armed for this start.
        public let guarded: Bool
        /// dns-ru is in it, so its self-check is worth running.
        public let usesDnsRu: Bool

        public init(content: String, state: String, warn: Bool, guarded: Bool = false, usesDnsRu: Bool = false) {
            self.content = content
            self.state = state
            self.warn = warn
            self.guarded = guarded
            self.usesDnsRu = usesDnsRu
        }

        public var line: String {
            "russia-direct: \(state) [lists \(RussiaDirectLists.revision)]"
        }
    }

    init() {}

    /// Where the marks live, and the check against the core; at every start of the tunnel.
    public func configure(basePath: String, checkConfig: @escaping (String) -> String?) {
        let directory = URL(fileURLWithPath: basePath, isDirectory: true)
            .appendingPathComponent(Self.directoryName, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            logger.error("no folder for the crash guard: \(error.localizedDescription, privacy: .public)")
        }
        lock.lock()
        self.directory = directory
        self.checkConfig = checkConfig
        lock.unlock()
    }

    /// A start of the tunnel: what the last session learned starts over.
    public func newSession() {
        lock.lock()
        sessionOffReason = nil
        lock.unlock()
    }

    /// The config to start for `base`, the config without the block, given
    /// the tunnel's start options. Never fails.
    public func prepare(_ base: String, startOptions: [String: NSObject]?) async -> Prepared {
        if let reason = admit() {
            return Prepared(content: Self.torrentsOnly(base, reason: reason), state: "off (\(reason))", warn: true)
        }
        if let reason = locked({ sessionOffReason }) {
            return Prepared(content: Self.torrentsOnly(base, reason: reason), state: "off (\(reason))", warn: true)
        }
        let decision = (startOptions?[Self.optionState] as? String) ?? (RussiaDirect.inUkrainianTimeZone() ? "user" : "on")
        let offReason: String? = decision == "on" ? nil : decision
        let extra = ((startOptions?[Self.optionExtra] as? String) ?? "").split(separator: ",").map(String.init).filter { !$0.isEmpty }
        let dnsRuFallback = (startOptions?[Self.optionDnsFallback] as? NSNumber)?.boolValue ?? false
        var sets: RussiaDirect.Sets?
        if offReason == nil {
            let verified = RuleSetFiles.verified()
            sets = verified.sets
            if let problem = verified.problem {
                logger.warning("rule sets unusable, Russian names go by suffixes only: \(problem, privacy: .public)")
            }
        }
        let result = RussiaDirect.apply(base, RussiaDirect.Options(
            offReason: offReason, sets: sets, dnsRuFallback: dnsRuFallback, extraExceptions: extra
        ))
        let warn = (result.applied && (sets == nil || dnsRuFallback))
            || result.state.hasPrefix("off (legacy") || result.state.hasPrefix("off (error")
        if result.json == base {
            return Prepared(content: base, state: result.state, warn: warn)
        }
        arm()
        if result.applied, let problem = await checkProblem(result.json, base: base) {
            disarm(survived: false)
            return Prepared(content: Self.torrentsOnly(base, reason: "check: \(problem)"), state: "off (check: \(problem))", warn: true)
        }
        return Prepared(content: result.json, state: result.state, warn: warn, guarded: true, usesDnsRu: result.usesDnsRu)
    }

    /// `base` with the plain-BitTorrent rule alone: what runs while the block
    /// is off for safety (crash guard, a failed start or check). Torrents go
    /// direct in every mode, and that rule alone cannot fail a start.
    public static func torrentsOnly(_ base: String, reason: String) -> String {
        RussiaDirect.apply(base, RussiaDirect.Options(offReason: reason)).json
    }

    /// The core runs `prepared`: once it has run a while, the crash guard comes off.
    public func onRunning(_ prepared: Prepared, stillRunning: @escaping @Sendable () -> Bool) {
        guard prepared.guarded else { return }
        let token = locked { armToken }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.surviveSeconds) { [self] in
            lock.lock()
            defer { lock.unlock() }
            if token == armToken, armedHere, stillRunning() {
                disarmLocked(survived: true)
            }
        }
    }

    /// The start or reload with the block failed, and the base started in its place.
    public func rolledBack(_ error: String) {
        lock.lock()
        sessionOffReason = "session: the start with it failed"
        disarmLocked(survived: false)
        lock.unlock()
        // The core names the set it could not read; then check the files again next time.
        if error.contains("rule-set") { RuleSetFiles.forget() }
    }

    /// The watchdog gave up on a start with the block: a strike now, and the
    /// rest of the session goes without it.
    public func startHung() {
        lock.lock()
        defer { lock.unlock() }
        guard armedHere else { return }
        armedHere = false
        armToken += 1
        var state = readGuard()
        let key = guardKey
        let strikes = (state.strikesFor == key ? state.strikes : 0) + 1
        state.pending = nil
        state.strikes = strikes
        state.strikesFor = key
        writeGuard(state)
        let reason = "crash guard: the start with it hung, \(strikes) of \(Self.maxStrikes)"
        logger.warning("\(reason, privacy: .public)")
        sessionOffReason = reason
    }

    /// The service stopped, in order or on an error it reported: no crash to guard against.
    public func onStopped() {
        disarm(survived: false)
    }

    /// state.json for the app's dns-ru self-check (and anyone reading the container).
    /// VPN4TV: `usesFakeIp`, dns-fakeip is in the running config, is for the
    /// app's FakeDNS self-check (FakeDnsHealthCheck).
    public func publish(_ prepared: Prepared, usesFakeIp: Bool = false) {
        guard let directory = locked({ directory }) else { return }
        let state: [String: Any] = [
            "line": prepared.line,
            "usesDnsRu": prepared.usesDnsRu,
            "usesFakeIp": usesFakeIp,
            "revision": RussiaDirectLists.revision,
            "at": Int(Date().timeIntervalSince1970),
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]) else { return }
        try? data.write(to: directory.appendingPathComponent(Self.stateFileName), options: .atomic)
    }

    /// state.json as last published: the answer to `stateRequest`.
    public var publishedState: Data? {
        locked { directory }.flatMap { try? Data(contentsOf: $0.appendingPathComponent(Self.stateFileName)) }
    }

    // MARK: - crash guard

    private struct GuardState {
        var pending: String?
        var strikes = 0
        var strikesFor: String?
    }

    private var guardKey: String {
        "\(appVersion):\(RussiaDirectLists.revision)"
    }

    private var guardURL: URL? {
        directory?.appendingPathComponent(Self.guardFileName)
    }

    private func readGuard() -> GuardState {
        guard let url = guardURL, let data = try? Data(contentsOf: url),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return GuardState() }
        return GuardState(
            pending: object["pending"] as? String,
            strikes: (object["strikes"] as? NSNumber)?.intValue ?? 0,
            strikesFor: object["strikesFor"] as? String
        )
    }

    /// Before the start it guards, and whole: rename(2) replaces the old file in one step.
    private func writeGuard(_ state: GuardState) {
        guard let url = guardURL else { return }
        var object: [String: Any] = ["strikes": state.strikes]
        if let pending = state.pending { object["pending"] = pending }
        if let strikesFor = state.strikesFor { object["strikesFor"] = strikesFor }
        do {
            let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            try data.write(to: url, options: .atomic)
        } catch {
            logger.error("crash guard not written: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The crash guard's mark: the key it is for and when the device booted ("140:ab12|1796201881").
    static func mark(_ key: String, bootedAt: Int?) -> String {
        guard let bootedAt else { return key }
        return "\(key)|\(bootedAt)"
    }

    /// A mark's key and boot time; an older build's mark is the key alone.
    static func readMark(_ mark: String) -> (key: String, bootedAt: Int?) {
        guard let bar = mark.lastIndex(of: "|") else { return (mark, nil) }
        return (String(mark[..<bar]), Int(mark[mark.index(after: bar)...]))
    }

    /// When the device booted, in seconds since 1970 (kern.boottime: kept right when the clock is set, unlike
    /// the uptime, which stops while the device sleeps).
    static func bootTime() -> Int? {
        var boot = timeval()
        var size = MemoryLayout<timeval>.stride
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &boot, &size, nil, 0) == 0, boot.tv_sec > 0 else { return nil }
        return Int(boot.tv_sec)
    }

    /// The device booted again between two [bootTime]s: they differ by more than a minute.
    static func deviceRestarted(since then: Int, now: Int?) -> Bool {
        guard let now else { return false }
        return abs(now - then) > 60
    }

    /// Consumes a mark an earlier start left. Nil: the block may go in.
    private func admit() -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard directory != nil else { return nil }
        var state = readGuard()
        let key = guardKey
        var strikes = state.strikesFor == key ? state.strikes : 0
        if let mark = state.pending, !armedHere {
            let (pending, bootedAt) = Self.readMark(mark)
            // A restart of the whole device ends any process; it says nothing about the block.
            let restarted = bootedAt.map { Self.deviceRestarted(since: $0, now: Self.bootTime()) } ?? false
            if restarted, pending == key {
                logger.info("crash guard: the last start with it ended with the device's restart, not counted")
            }
            // An older version's mark says nothing about this one.
            let counts = pending == key && !restarted
            if counts { strikes += 1 }
            state.pending = nil
            state.strikes = strikes
            state.strikesFor = key
            writeGuard(state)
            if counts {
                let reason = "crash guard: the last start with it did not survive, \(strikes) of \(Self.maxStrikes)"
                logger.warning("\(reason, privacy: .public)")
                sessionOffReason = reason
                return reason
            }
        }
        if strikes >= Self.maxStrikes { return "crash guard: off until the next version or lists" }
        return nil
    }

    private func arm() {
        lock.lock()
        defer { lock.unlock() }
        // A reload while armed: the mark is on disk already, only the 30 s start over.
        if !armedHere {
            var state = readGuard()
            state.pending = Self.mark(guardKey, bootedAt: Self.bootTime())
            writeGuard(state)
        }
        armedHere = true
        armToken += 1
    }

    private func disarm(survived: Bool) {
        lock.lock()
        disarmLocked(survived: survived)
        lock.unlock()
    }

    private func disarmLocked(survived: Bool) {
        guard armedHere else { return }
        armedHere = false
        armToken += 1
        var state = readGuard()
        state.pending = nil
        // Only a block that ran proves the earlier strikes were bad luck.
        if survived {
            state.strikes = 0
            state.strikesFor = nil
        }
        writeGuard(state)
    }

    // MARK: - checkConfig

    /// Why checkConfig refuses `content`, the config with the block, or nil.
    /// The block is blamed only if `base`, the same config without it, passes:
    /// a check that refuses both says nothing about the block, and the start
    /// (with its retry without the block) decides as before. Nil also when the
    /// check is not available.
    private func checkProblem(_ content: String, base: String) async -> String? {
        guard let check = locked({ checkConfig }), let key = checkKey(content) else { return nil }
        let checkedURL = locked { directory }?.appendingPathComponent(Self.checkedFileName)
        if let checkedURL, let checked = try? String(contentsOf: checkedURL, encoding: .utf8), checked == key {
            return nil
        }
        if let verdict = locked({ checkVerdicts[key] }) {
            return verdict
        }
        let logger = self.logger
        let verdict: String? = await BlockingIO.run {
            guard let problem = check(content) else {
                if let checkedURL { try? key.write(to: checkedURL, atomically: true, encoding: .utf8) }
                return nil
            }
            if check(base) != nil {
                logger.warning("checkConfig refuses the config without Russia direct too, leaving it to the start: \(problem, privacy: .public)")
                return nil
            }
            logger.warning("checkConfig refused the config with Russia direct: \(problem, privacy: .public)")
            return String(problem.prefix(200))
        }
        locked { checkVerdicts[key] = verdict }
        return verdict
    }

    /// App version and the sha256 of what the block touches: the DNS section
    /// without pinned server addresses (they change with every resolution) and
    /// the route. Bridge credentials, new per process, are outside both.
    private func checkKey(_ content: String) -> String? {
        guard let root = JSON.object(content) else { return nil }
        var dns = root["dns"] as? [String: Any] ?? [:]
        if let servers = dns["servers"] as? [Any] {
            dns["servers"] = servers.map { item -> Any in
                guard var server = item as? [String: Any] else { return item }
                server.removeValue(forKey: "predefined")
                return server
            }
        }
        let material: [String: Any] = ["dns": dns, "route": root["route"] as? [String: Any] ?? [:]]
        guard let data = try? JSONSerialization.data(withJSONObject: material, options: [.sortedKeys]) else { return nil }
        let sha256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return "\(appVersion):\(sha256)"
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
