import Darwin
import Foundation

/// VPN4TV: for Send to support, whether each local bridge of the running
/// config takes a connection, port by port, at the moment of the report
/// (Android's bg/BridgeCheck.kt, 5.7.0). A connect that is refused means
/// nothing listens there; one that gets no answer means the port is held but
/// nothing takes connections on it.
///
/// Why: support case of 2026-11-26 (a SaluteTV, Android 9): every connection
/// of the core to the xray bridge's port ended in "i/o timeout", and the report
/// could not tell a bridge that had stopped from a port the firmware drops.
///
/// Run in the extension, where the core dials its bridges: on Darwin they
/// listen on 127.0.0.1 (BridgePorts.socksHost). All ports at once, one thread,
/// at most `timeout`.
public enum BridgeCheck {
    static let host = BridgePorts.socksHost
    static let timeout: TimeInterval = 1.5
    static let maxPorts = 24

    /// The ports of the outbounds to a local bridge, ascending, once each.
    static func portsOf(_ config: String) -> [Int] {
        guard let outbounds = JSON.object(config)?["outbounds"] as? [[String: Any]] else { return [] }
        var ports = Set<Int>()
        for outbound in outbounds where outbound["server"] as? String == host {
            if let port = outbound["server_port"] as? Int, (1 ... 65535).contains(port) {
                ports.insert(port)
            }
        }
        return ports.sorted()
    }

    /// Which bridge a port is: each has its own thousand above the base (BridgePorts).
    static func bridgeOf(_ port: Int, base: Int) -> String {
        guard port >= base else { return "bridge" }
        switch (port - base) / 1000 {
        case 0: return "xray"
        case 1: return "outline"
        case 2: return "wireproxy"
        case 3: return "olcrtc"
        case 4: return "trusttunnel"
        default: return "bridge"
        }
    }

    /// "bridges: xray :20340 accepts in 2 ms, :20341 no answer in 1.5 s; outline :21340 refused".
    static func line(_ ports: [Int], base: Int, results: [Int: String]) -> String {
        let shown = Array(ports.prefix(maxPorts))
        var order: [String] = []
        var byBridge: [String: [String]] = [:]
        for port in shown {
            let bridge = bridgeOf(port, base: base)
            if byBridge[bridge] == nil { order.append(bridge) }
            byBridge[bridge, default: []].append(":\(port) \(results[port] ?? "not checked")")
        }
        let more = ports.count > shown.count ? "; \(ports.count - shown.count) more not checked" : ""
        return "bridges: " + order.map { "\($0) " + byBridge[$0]!.joined(separator: ", ") }.joined(separator: "; ") + more
    }

    /// The line for the report, nil when the running config has no bridge.
    static func reportLine(_ ports: [Int], base: Int) -> String? {
        guard !ports.isEmpty else { return nil }
        return line(ports, base: base, results: probe(Array(ports.prefix(maxPorts))))
    }

    /// Each port: "accepts in N ms", "refused", "no answer in 1.5 s", or the error.
    static func probe(_ ports: [Int], host: String = host, timeout: TimeInterval = timeout) -> [Int: String] {
        var results: [Int: String] = [:]
        var pending: [(port: Int, fd: Int32)] = []
        let started = Date()
        func accepted() -> String {
            "accepts in \(Int(Date().timeIntervalSince(started) * 1000)) ms"
        }
        for port in ports {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else {
                results[port] = "not connected: socket: \(String(cString: strerror(errno)))"
                continue
            }
            var on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK)
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = in_port_t(UInt16(truncatingIfNeeded: port).bigEndian)
            inet_pton(AF_INET, host, &address.sin_addr)
            let result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if result == 0 {
                results[port] = accepted()
                close(fd)
            } else if errno == EINPROGRESS {
                pending.append((port, fd))
            } else {
                results[port] = failure(errno)
                close(fd)
            }
        }
        let deadline = started.addingTimeInterval(timeout)
        while !pending.isEmpty {
            let left = deadline.timeIntervalSinceNow
            if left <= 0 { break }
            var fds = pending.map { pollfd(fd: $0.fd, events: Int16(POLLOUT), revents: 0) }
            let ready = poll(&fds, nfds_t(fds.count), Int32((left * 1000).rounded(.up)))
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            var still: [(port: Int, fd: Int32)] = []
            for (index, entry) in pending.enumerated() {
                guard fds[index].revents != 0 else {
                    still.append(entry)
                    continue
                }
                var error: Int32 = 0
                var length = socklen_t(MemoryLayout<Int32>.size)
                getsockopt(entry.fd, SOL_SOCKET, SO_ERROR, &error, &length)
                results[entry.port] = error == 0 ? accepted() : failure(error)
                close(entry.fd)
            }
            pending = still
        }
        for entry in pending {
            results[entry.port] = "no answer in \(String(format: "%g", timeout)) s"
            close(entry.fd)
        }
        return results
    }

    private static func failure(_ code: Int32) -> String {
        code == ECONNREFUSED ? "refused" : "not connected: \(String(cString: strerror(code)))"
    }
}
