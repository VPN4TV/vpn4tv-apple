import Foundation
import Network

// VPN4TV: post-connect FakeDNS self-heal (Swift port of the Android
// runFakeDnsHealthCheck). FakeDNS is default-on and rewrites DNS for the whole
// tunnel; on a network where the fakeip/domain path is broken it silently kills
// browsing. Runs from the APP process (its traffic traverses the tunnel — the NE
// process's own traffic does NOT, so this can't live in the extension). One-shot
// per connect via `running` + the persisted fakeDnsAutoDisabled flag, so there is
// no probe→restart→probe loop.
public enum FakeDnsHealthCheck {
    private static var running = false

    /// Call when the tunnel reaches connected. No-op unless FakeDNS is actually
    /// active in the running config (enabled + not already auto-disabled).
    public static func runIfNeeded(_ profile: ExtensionProfile) {
        Task { await run(profile) }
    }

    private static func run(_ profile: ExtensionProfile) async {
        if running { return }
        running = true
        defer { running = false }

        // FakeDNS not in the running config → nothing to heal.
        if await !(SharedPreferences.fakeDnsEnabled.get()) { return }
        if await SharedPreferences.fakeDnsAutoDisabled.get() { return }

        try? await Task.sleep(nanoseconds: 3 * NSEC_PER_SEC) // let tunnel + bridges settle
        if await !isConnected(profile) { return }

        // fakeip/domain path healthy?
        if await probeGenerate204() { return }
        if await !isConnected(profile) { return }

        // Discriminator: is the proxy itself down (then stripping FakeDNS won't
        // help and would forfeit DNS-bypass), or is only the fakeip path broken?
        // Connect to a stable anycast IP through the tunnel — by IP, so no DNS.
        if await !probeProxyAliveByIP() { return }
        if await !isConnected(profile) { return }

        // Proxy alive but fakeip broken → disable FakeDNS and restart so
        // prepareStartOptions regenerates the config with stripFakeDns.
        await SharedPreferences.fakeDnsAutoDisabled.set(true)
        try? await profile.stop()
        try? await profile.start()
    }

    private static func isConnected(_ profile: ExtensionProfile) async -> Bool {
        await MainActor.run { profile.status.isConnectedStrict }
    }

    /// GET YouTube's generate_204 through the tunnel. Any HTTP response means the
    /// fakeip→sniff→proxy path works. 3 attempts to ride out the flaky first
    /// seconds after connect.
    private static func probeGenerate204() async -> Bool {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let session = URLSession(configuration: config)
        guard let url = URL(string: "https://www.youtube.com/generate_204") else { return false }
        for _ in 0 ..< 3 {
            do {
                let (_, response) = try await session.data(from: url)
                if response is HTTPURLResponse { return true }
            } catch {
                try? await Task.sleep(nanoseconds: 1 * NSEC_PER_SEC)
            }
        }
        return false
    }

    /// TCP-connect to a stable anycast IP:443 through the tunnel (no DNS). Success
    /// on either = the selected outbound is forwarding. Russia direct's dns-ru
    /// self-check (RussiaDirectDnsCheck) asks it too.
    static func probeProxyAliveByIP() async -> Bool {
        for ip in ["1.1.1.1", "8.8.8.8"] {
            if await tcpConnect(host: ip, port: 443, timeout: 5) { return true }
        }
        return false
    }

    private static func tcpConnect(host: String, port: UInt16, timeout: TimeInterval) async -> Bool {
        await withCheckedContinuation { cont in
            let conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
            var finished = false
            func finish(_ ok: Bool) {
                if finished { return }; finished = true
                conn.cancel()
                cont.resume(returning: ok)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(false) }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .cancelled: finish(false)
                default: break
                }
            }
            conn.start(queue: DispatchQueue.global())
        }
    }
}
