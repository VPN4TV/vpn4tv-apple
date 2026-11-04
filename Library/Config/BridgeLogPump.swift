import Foundation

// VPN4TV: the Outline and AmneziaWG bridges keep their own log, a ring of the
// last 200 lines in the core (LibboxOutlineLog, LibboxWireproxyLog) that
// nothing on Apple read. Every 5 s, while one of them runs, the lines new
// since the last look go to the core's log (the Logs screen, OOM reports),
// at most 10 per bridge each time. The per-connection lines (dialing, ok,
// piping, pipe closed, WireGuard's keepalives) stay out unless they report a
// failure (Android's OutlineBridge/WgBridge dump them all into logcat).
final class BridgeLogPump: @unchecked Sendable {
    private static let interval: TimeInterval = 5
    private static let perTick = 10

    private struct Source {
        let name: String
        let running: () -> Bool
        let read: () -> String
        var seen: [String] = []
    }

    private let lock = NSLock()
    private var timer: DispatchSourceTimer?
    private var sources: [Source] = [
        Source(name: "outline", running: { OutlineBridge.running }, read: { VTOutlineLog() }),
        Source(name: "awg", running: { WireproxyBridge.running }, read: { VTWireproxyLog() }),
    ]

    /// `write` hears a line for the core's log (libbox level, text).
    func start(_ write: @escaping (Int32, String) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard self.timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + Self.interval, repeating: Self.interval, leeway: .seconds(1))
        timer.setEventHandler { [weak self] in self?.tick(write) }
        self.timer = timer
        timer.resume()
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        timer?.cancel()
        timer = nil
    }

    private func tick(_ write: (Int32, String) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        for index in sources.indices where sources[index].running() {
            let text = sources[index].read()
            let lines = text.isEmpty ? [] : text.components(separatedBy: "\n")
            let fresh = Self.newLines(lines, after: sources[index].seen)
            sources[index].seen = Array(lines.suffix(3))
            let worth = fresh.filter(Self.worthForwarding)
            for line in worth.prefix(Self.perTick) {
                let alarming = Self.isAlarming(line)
                // libbox log levels: 3 warn, 4 info.
                write(alarming ? 3 : 4, (alarming ? "WARN " : "INFO ") + sources[index].name + ": " + line)
            }
            if worth.count > Self.perTick {
                write(4, "INFO \(sources[index].name): \(worth.count - Self.perTick) more lines")
            }
        }
    }

    /// The lines after the last ones seen (`seen`, its last three): all of
    /// them when those are gone from the ring.
    private static func newLines(_ lines: [String], after seen: [String]) -> [String] {
        guard !seen.isEmpty, lines.count >= seen.count else { return lines }
        var end = lines.count
        while end >= seen.count {
            if Array(lines[(end - seen.count) ..< end]) == seen {
                return Array(lines[end...])
            }
            end -= 1
        }
        return lines
    }

    private static func isAlarming(_ line: String) -> Bool {
        ["fail", "Fail", "ERR", "error", "refused", "timeout", "timed out", "did not complete", "dropped", "no key", "no UDP", "unreachable"]
            .contains { line.contains($0) }
    }

    private static func worthForwarding(_ line: String) -> Bool {
        if line.hasPrefix("pipe closed") { return false }
        if isAlarming(line) { return true }
        return !["socks handshake ok", "dialing ", "ok, piping", "wg: ", "fd="].contains { line.contains($0) }
    }
}
