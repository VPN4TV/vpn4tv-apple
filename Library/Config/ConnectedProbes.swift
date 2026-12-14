import Foundation

/// VPN4TV: a delay probe of one server right after its bridge's client has
/// connected. Port of Android's bg/ConnectedProbes.kt.
///
/// A TrustTunnel client's SOCKS listener serves only while the client is
/// connected to its endpoint (the kill switch, see TrustTunnelBridge). A delay
/// probe of the core that found it otherwise failed, and the server stood with a
/// dash on the Servers screen and out of "auto" until a later round, five
/// minutes. Two ways there, both measured on Android on 2026-12-13:
///
///  - An idle session. The network between the device and the endpoint (a NAT)
///    silently drops a connection that has been idle for some minutes: between 5
///    and 8.5 on the home network of the test, where the endpoint still held the
///    connection open and had heard nothing of the client's packets. The client
///    sends nothing on an idle session, so it learns from the next request: its
///    health check goes unanswered for 7 s, then it reconnects in about 1.5 s.
///    The core probes an idle server every ten minutes (a round skips a result
///    younger than its five), so that request was the probe: a Mi Box had the
///    dash for five minutes of every fifteen.
///  - A start. Before its first connection the client rejects a request at once,
///    and the core's first round may reach the server earlier.
///
/// Now the bridge says when a client has connected, at a start and after every
/// lost connection, and the core is asked to probe that one server again.
///
/// `probe` returns false when the core did not take the request: it is still
/// starting or reloading, and may have probed the server a moment ago already.
/// Asked again every `retry`, `attempts` times at most. The first request goes
/// `settle` after the connection, so a round's probe that failed just before it
/// has ended and cannot erase the answer; connections of one server within that
/// time are one probe.
///
/// What this does not change: the user's own first request after such idle
/// minutes through a TrustTunnel server still waits those 7 s and fails once.
/// That needs a keepalive in the client itself.
final class ConnectedProbes {
    static let settle: TimeInterval = 0.7
    static let retry: TimeInterval = 1

    /// A core that has not started 15 s after a client connected probes the server itself, connected.
    static let attempts = 15

    typealias Schedule = (_ delay: TimeInterval, _ action: @escaping () -> Void) -> Void

    private let schedule: Schedule
    private let probe: (String) -> Bool
    private let attempts: Int
    private let lock = NSLock()
    private var pending = Set<String>()
    private var session = 0

    init(schedule: @escaping Schedule, attempts: Int = ConnectedProbes.attempts, probe: @escaping (String) -> Bool) {
        self.schedule = schedule
        self.attempts = attempts
        self.probe = probe
    }

    /// The client of the server `tag` has connected. Called on the bridge's own thread: returns at once.
    func connected(_ tag: String) {
        lock.lock()
        guard pending.insert(tag).inserted else {
            lock.unlock()
            return
        }
        let mine = session
        lock.unlock()
        schedule(Self.settle) { [weak self] in self?.ask(tag, mine, 1) }
    }

    /// The bridges were stopped or started anew: what was waiting is not for them.
    func reset() {
        lock.lock(); defer { lock.unlock() }
        session += 1
        pending.removeAll()
    }

    private func ask(_ tag: String, _ mine: Int, _ attempt: Int) {
        lock.lock()
        let current = mine == session
        lock.unlock()
        guard current else { return }
        let taken = probe(tag)
        lock.lock()
        guard mine == session else {
            lock.unlock()
            return
        }
        if taken || attempt >= attempts {
            pending.remove(tag)
            lock.unlock()
            return
        }
        lock.unlock()
        schedule(Self.retry) { [weak self] in self?.ask(tag, mine, attempt + 1) }
    }

    /// The core's outbounds to the bridges listening on `host`, by port: the tag
    /// the core knows a bridge's endpoint by. Empty for a config that does not read.
    static func tagsByPort(_ config: String, host: String) -> [Int: String] {
        guard let outbounds = JSON.object(config)?["outbounds"] as? [[String: Any]] else { return [:] }
        var tags: [Int: String] = [:]
        for outbound in outbounds where outbound["type"] as? String == "socks" && outbound["server"] as? String == host {
            guard let port = outbound["server_port"] as? Int, port > 0,
                  let tag = outbound["tag"] as? String, !tag.isEmpty
            else { continue }
            tags[port] = tag
        }
        return tags
    }
}
