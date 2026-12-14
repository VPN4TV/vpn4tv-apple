import Foundation
import os
import VPN4TVTrustTunnel

// VPN4TV: TrustTunnel as a bridge under sing-box, as on Android
// (com.vpn4tv.app.trusttunnel.TrustTunnelBridge): one TrustTunnel client per
// tt:// link inside the extension, each with a SOCKS5 listener on the loopback
// that sing-box reaches through a socks outbound. The client is AdGuard's C++
// library in our own framework (VPN4TVTrustTunnel, built from the library's
// vpn4tv-apple branch). No socket protection is needed here: the extension's own
// sockets never enter its tunnel.
enum TrustTunnelBridge {
    private static let logger = Logger(category: "TrustTunnel")
    private static let lock = NSLock()
    private static var clients: [(port: Int, client: VTTrustTunnelClient)] = []
    private(set) static var running = false

    /// The library's own "system" DNS proxy forwards here: a closed port below 1024
    /// on the loopback. That proxy listens on 127.0.0.1 without a password whatever
    /// the link holds; sent nowhere, it gives away nothing.
    private static let systemDnsDeadEnd = "127.0.0.1:9"

    /// Each client costs some 2-6 MB outside the Go heap, and the packet-tunnel
    /// extension has 50 MB on iOS (no published figure on tvOS): only the first few
    /// links get a client there; the rest are left out with a log line, and urltest
    /// marks their outbounds dead. macOS has no such limit.
    #if os(macOS)
        private static let clientLimit = Int.max
    #else
        private static let clientLimit = 2
    #endif

    /// The library's VPN_SS_CONNECTED: the session to the endpoint is up, and the
    /// listener, which refuses every request until then, serves.
    private static let connectedState = 2

    /// `onConnected` gets an endpoint's port each time its client has connected,
    /// the first time and after a lost connection. Called on the library's
    /// thread, so it must return at once.
    static func start(_ configJSON: String, onConnected: @escaping (Int) -> Void = { _ in }) throws {
        lock.lock(); defer { lock.unlock() }
        if running || !clients.isEmpty { stopLocked() }
        guard let root = JSON.object(configJSON), let endpoints = root["endpoints"] as? [[String: Any]], !endpoints.isEmpty else {
            throw NSError(domain: "TrustTunnelBridge", code: 1, userInfo: [NSLocalizedDescriptionKey: "no TrustTunnel endpoints"])
        }
        // One setting for the whole process, read by each client at start.
        _ = VTTrustTunnelClient.setSystemDnsServers([systemDnsDeadEnd])
        VTTrustTunnelClient.setLogHandler({ level, line in
            // 0 error, 1 warn: the rest is per-connection noise.
            if level <= 1 { logger.warning("\(LogPrivacy.redactLinks(LogPrivacy.redactCoreLine(line)), privacy: .public)") }
        }, level: 1)
        do {
            for (index, entry) in endpoints.enumerated() {
                guard let url = entry["url"] as? String, let port = entry["port"] as? Int else { continue }
                if clients.count >= clientLimit {
                    logger.warning("endpoint \(index) on port \(port) left out: \(clientLimit) TrustTunnel clients at most here")
                    continue
                }
                let toml = try buildToml(link: url, port: port,
                                         username: entry["username"] as? String ?? "",
                                         password: entry["password"] as? String ?? "")
                let client = try VTTrustTunnelClient(config: toml) { state in
                    logger.info("endpoint \(index): state \(state)")
                    if state == connectedState { onConnected(port) }
                }
                try client.start()
                clients.append((port, client))
                logger.info("endpoint \(index): SOCKS5 on \(BridgePorts.socksHost):\(port)")
            }
            running = true
        } catch {
            logger.error("start failed: \(error.localizedDescription)")
            stopLocked()
            throw error
        }
    }

    static func stop() {
        lock.lock(); defer { lock.unlock() }
        stopLocked()
    }

    static func notifySleep() {
        lock.lock(); defer { lock.unlock() }
        clients.forEach { $0.client.notifySleep() }
    }

    static func notifyWake() {
        lock.lock(); defer { lock.unlock() }
        clients.forEach { $0.client.notifyWake() }
    }

    private static func stopLocked() {
        for entry in clients { entry.client.stop() }
        clients.removeAll()
        if running { logger.info("trusttunnel bridge stopped") }
        running = false
    }

    /// [endpoint] from the link plus what the SOCKS mode needs. The library refuses a
    /// config without vpn_mode. The kill switch must be on: while the client recovers
    /// a lost or never-made connection, the listener without it holds a request up to
    /// 3 s and then sends it out directly, from the device's own address, around the
    /// tunnel; with it the request is refused and sing-box fails over.
    static func buildToml(link: String, port: Int, username: String, password: String) throws -> String {
        let endpoint = withoutDnsUpstreams(try VTTrustTunnelClient.decodeDeepLink(link))
        var toml = "vpn_mode = \"general\"\nkillswitch_enabled = true\n"
        toml += endpoint.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        toml += "\n[listener.socks]\naddress = \"\(BridgePorts.socksHost):\(port)\"\n"
        // The loopback is open to every process on the device: see BridgeAuth.
        if !username.isEmpty {
            toml += "username = \(tomlString(username))\npassword = \(tomlString(password))\n"
        }
        return toml
    }

    private static func tomlString(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// The TOML a tt:// link decodes to, minus dns_upstreams. With them the library
    /// raises its own DNS proxy, a password-less loopback listener that resolves
    /// through the tunnel; sing-box does the DNS anyway, and a name in a CONNECT is
    /// resolved by the TrustTunnel endpoint. As Android's TtToml.withoutDnsUpstreams.
    static func withoutDnsUpstreams(_ toml: String) -> String {
        var kept: [Substring] = []
        var inArray = false
        for line in toml.split(separator: "\n", omittingEmptySubsequences: false) {
            if inArray {
                if line.contains("]") { inArray = false }
                continue
            }
            if line.range(of: "^\\s*dns_upstreams\\s*=", options: .regularExpression) != nil {
                let value = line.split(separator: "=", maxSplits: 1).dropFirst().first ?? ""
                if value.contains("["), !value.contains("]") { inArray = true }
                continue
            }
            kept.append(line)
        }
        return kept.joined(separator: "\n")
    }
}
