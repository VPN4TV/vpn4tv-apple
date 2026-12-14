import Foundation

/// VPN4TV: «download the key now» — our key server's generation number, asked
/// for while the app runs. Port of GenerationWatch.kt (Android 5.8.2).
///
/// Why: on 2026-12-14 four servers were taken out of every key at 09:32 UTC,
/// and devices left them only as their keys' own refresh came round, hours
/// later. The key server now has one number for all subscribers, the
/// generation, which grows whenever it changes the keys for a reason that
/// cannot wait: `GET /gen` on it and on its mirror answers with the number and
/// `spread=<seconds>` on two lines, and a key's download carries the number it
/// was made for in `x-vpn4tv-gen`.
///
/// So each key of our server remembers the number of its last download
/// (`known`), and every `poll` the server is asked (`ask`: a short wait, the
/// mirror next; any failure is no answer and is passed over). A number greater
/// than a key remembers means that key is downloaded and put into effect
/// (`refresh`), after a wait of a random part of `spread` so that the devices
/// do not all come at once. A download that fails is tried again with a
/// growing pause (`retry`), not at every poll. A number that is not greater,
/// or an answer that is not a number, changes nothing. A key whose download
/// carried no number does not take part, and with no such key nobody is asked.
///
/// A refresh that came for a number is not repeated for it, whatever number
/// its own download carried: a server that answers `/gen` ahead of its keys
/// would otherwise be asked for the key at every poll.
final class GenerationWatch {
    struct Answer: Equatable {
        let generation: Int64
        let spread: TimeInterval
    }

    static let pollRange: ClosedRange<TimeInterval> = 180 ... 300
    static let defaultSpread: TimeInterval = 120
    static let maxSpread: TimeInterval = 600
    /// The pause before the next try of a download that failed: grows, then stays at half an hour.
    static let retry: [TimeInterval] = [60, 120, 300, 600, 1800]

    private struct Key {
        /// The number a refresh is under way or has come for.
        var handled: Int64 = 0
        var pending = false
        var failures = 0
        var notBefore: TimeInterval = 0
    }

    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    private let random: (TimeInterval) -> TimeInterval
    private let ask: () -> Answer?
    private let known: () -> [Int64: Int64]
    private let refresh: (Int64) -> Bool
    private let poll: () -> TimeInterval
    private let now: () -> TimeInterval
    private let lock = NSLock()
    private var keys: [Int64: Key] = [:]

    /// - Parameters:
    ///   - random: a wait in `0...until`.
    ///   - known: the keys of our server, id → the number its last download carried.
    ///   - refresh: download the key and put it into effect; whether the download came.
    init(
        schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void,
        random: @escaping (TimeInterval) -> TimeInterval,
        ask: @escaping () -> Answer?,
        known: @escaping () -> [Int64: Int64],
        refresh: @escaping (Int64) -> Bool,
        poll: @escaping () -> TimeInterval = { TimeInterval.random(in: GenerationWatch.pollRange) },
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.schedule = schedule
        self.random = random
        self.ask = ask
        self.known = known
        self.refresh = refresh
        self.poll = poll
        self.now = now
    }

    func start() {
        schedule(poll()) { [self] in
            look()
            start()
        }
    }

    private func look() {
        let remembered = known()
        lock.lock()
        keys = keys.filter { remembered[$0.key] != nil }
        lock.unlock()
        guard !remembered.isEmpty, let answer = ask() else { return }
        for (id, number) in remembered {
            lock.lock()
            var key = keys[id] ?? Key()
            let due: Bool
            if answer.generation <= number || (answer.generation <= key.handled && key.failures == 0) {
                due = false
            } else if key.pending || now() < key.notBefore {
                due = false
            } else {
                key.pending = true
                due = true
            }
            keys[id] = key
            lock.unlock()
            if due {
                schedule(random(answer.spread)) { [self] in fetch(id, answer.generation) }
            }
        }
    }

    private func fetch(_ id: Int64, _ generation: Int64) {
        let came = refresh(id)
        lock.lock()
        defer { lock.unlock() }
        guard var key = keys[id] else { return }
        key.pending = false
        key.handled = generation
        if came {
            key.failures = 0
            key.notBefore = 0
        } else {
            key.notBefore = now() + Self.retry[min(key.failures, Self.retry.count - 1)]
            key.failures += 1
        }
        keys[id] = key
    }

    /// The answer of `/gen`: a whole number on the first line, `spread=<seconds>`
    /// on a later one (120 s without it). Anything else is no answer.
    static func parse(_ text: String) -> Answer? {
        let lines = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let generation = number(lines.first) else { return nil }
        var spread = defaultSpread
        for line in lines.dropFirst() where line.hasPrefix("spread=") {
            if let seconds = number(String(line.dropFirst("spread=".count))) {
                spread = min(TimeInterval(seconds), maxSpread)
            }
            break
        }
        return Answer(generation: generation, spread: spread)
    }

    /// A whole number of at most 18 digits and nothing else (a key's `x-vpn4tv-gen` as well).
    static func number(_ text: String?) -> Int64? {
        guard let text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty, text.count <= 18,
              text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int64(text)
    }
}
