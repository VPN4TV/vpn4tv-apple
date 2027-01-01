import Foundation
import os

// VPN4TV: post-connect FakeDNS self-heal (Swift port of the Android
// runFakeDnsHealthCheck). FakeDNS is default-on and rewrites DNS for the whole
// tunnel; on a network where the fakeip/domain path is broken it silently kills
// browsing. Runs from the APP process (its traffic traverses the tunnel — the NE
// process's own traffic does NOT, so this can't live in the extension). Armed by
// ExtensionEnvironments once per connection, whatever started the tunnel. One-shot
// via `running` + the persisted fakeDnsAutoDisabled flag, which only the next
// start the user asks for clears (ExtensionProfile.start), so there is no
// probe→reload→probe loop.
public enum FakeDnsHealthCheck {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "vpn4tv", category: "FakeDnsHealthCheck")
    @MainActor private static var running = false

    /// Call when the tunnel reaches connected. No-op unless dns-fakeip is in
    /// the running config and FakeDNS is not auto-disabled already.
    /// `interrupted`: the app left the foreground since the check began; its
    /// probes then failed for that alone and decide nothing.
    @MainActor public static func runIfNeeded(_ profile: ExtensionProfile, interrupted: @escaping @MainActor () -> Bool) {
        if running { return }
        running = true
        Task {
            await run(profile, interrupted)
            running = false
        }
    }

    private static func run(_ profile: ExtensionProfile, _ interrupted: @escaping @MainActor () -> Bool) async {
        if await SharedPreferences.fakeDnsAutoDisabled.get() { return }
        // FakeDNS not in the running config (turned off, a profile made only of
        // bridges) → nothing to heal. The extension says what runs.
        if await !RussiaDirectDnsCheck.runningState("usesFakeIp", profile) { return }

        try? await Task.sleep(nanoseconds: 3 * NSEC_PER_SEC) // let tunnel + bridges settle
        if await !stillWanted(profile, interrupted) { return }

        // fakeip/domain path healthy?
        if await probeGenerate204() {
            logger.info("FakeDNS health check OK")
            return
        }
        if await !stillWanted(profile, interrupted) { return }

        // Discriminator: is the proxy itself down (then stripping FakeDNS won't
        // help and would forfeit DNS-bypass), or is only the fakeip path broken?
        if await !probeProxyAliveByIP() {
            logger.warning("FakeDNS health check: no answer by name, but the proxy is down too — not blaming FakeDNS")
            return
        }
        if await !stillWanted(profile, interrupted) { return }

        // Proxy alive but fakeip broken → FakeDNS off for this session; the
        // reload sends the running extension options built without it
        // (prepareStartOptions, stripFakeDns): no teardown, the VPN stays up.
        logger.warning("FakeDNS health check FAILED — the proxy answers, the fakeip path does not; FakeDNS off for this session, reloading")
        await SharedPreferences.fakeDnsAutoDisabled.set(true)
        do {
            try await profile.reloadService()
        } catch {
            logger.error("FakeDNS self-heal reload: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Still connected (a reload under way counts), and the app stayed in the foreground.
    private static func stillWanted(_ profile: ExtensionProfile, _ interrupted: @escaping @MainActor () -> Bool) async -> Bool {
        await MainActor.run { profile.status.isConnectedStrict && !interrupted() }
    }

    /// GET YouTube's generate_204 through the tunnel. Any HTTP response means the
    /// fakeip→sniff→proxy path works. 3 attempts to ride out the flaky first
    /// seconds after connect.
    private static func probeGenerate204() async -> Bool {
        let session = probeSession()
        defer { session.invalidateAndCancel() }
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

    /// HTTPS by IP through the tunnel, no DNS: an answer means the selected
    /// outbound forwards. A TLS handshake and an HTTP response need the far
    /// end; the bare TCP connect used before proved nothing, as the tun's
    /// mixed stack completes the handshake locally before it dials the proxy
    /// (sing-tun stack_system). Both certificates carry the IP address. Russia
    /// direct's dns-ru self-check (RussiaDirectDnsCheck) asks it too.
    static func probeProxyAliveByIP() async -> Bool {
        let session = probeSession()
        defer { session.invalidateAndCancel() }
        for address in ["https://1.1.1.1/cdn-cgi/trace", "https://8.8.8.8/"] {
            guard let url = URL(string: address) else { continue }
            do {
                let (_, response) = try await session.data(from: url)
                if response is HTTPURLResponse { return true }
            } catch {
                logger.warning("proxy probe \(address, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        return false
    }

    /// One ephemeral session per probe round, invalidated after it. Redirects
    /// are not followed: the redirect is an answer already, and 8.8.8.8 sends
    /// to dns.google, a name the proxy probe must not need.
    private static func probeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse,
            newRequest _: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }
}
