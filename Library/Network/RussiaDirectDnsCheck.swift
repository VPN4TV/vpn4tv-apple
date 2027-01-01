import Foundation
import Network
import os

// VPN4TV: the dns-ru self-check of Russia direct (Android
// BoxService.runDnsRuHealthCheck). Russian names resolve at Yandex over TCP 53,
// outside the tunnel; where that port is closed (hotels, offices, some
// networks abroad) they would stop resolving. After connect, ask for one
// through the tunnel as an app's query goes: to the tun's DNS address, taken
// by the core and sent by our rule to dns-ru. If dns-ru does not answer while
// the proxy does, Russian names resolve through dns-direct for the session
// (SharedPreferences.ruDirectDnsFallback, passed in the start options), and
// the tunnel reloads. Only ever falls back, once per session.
//
// Runs from the APP, like FakeDnsHealthCheck: the extension's own traffic does
// not go through its tunnel. The extension writes state.json after every start
// and reload (RussiaDirectRuntime.publish), which says whether dns-ru is in the
// running config at all. Armed by ExtensionEnvironments once per connection.
public enum RussiaDirectDnsCheck {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "vpn4tv", category: "RussiaDirectDnsCheck")
    @MainActor private static var running = false

    /// The tun's DNS address (ConfigGenerator: 172.19.0.1/30), the one the system resolver asks.
    private static let tunDns = "172.19.0.2"
    private static let probeName = "ya.ru"

    /// Call when the tunnel reaches connected. No-op unless dns-ru is in the running config.
    /// `interrupted`: the app left the foreground since the check began (FakeDnsHealthCheck).
    @MainActor public static func runIfNeeded(_ profile: ExtensionProfile, interrupted: @escaping @MainActor () -> Bool) {
        if running { return }
        running = true
        Task {
            await run(profile, interrupted)
            running = false
        }
    }

    private static func run(_ profile: ExtensionProfile, _ interrupted: @escaping @MainActor () -> Bool) async {
        if await !wanted(profile, interrupted) { return }
        try? await Task.sleep(nanoseconds: 4 * NSEC_PER_SEC) // let the tunnel and bridges settle
        // A second round a minute later when the first cannot tell: the proxy
        // was not up yet either (slow bridges, a start at boot).
        for round in 1 ... 2 {
            if await !wanted(profile, interrupted) { return }
            if await probeDnsRu(attempts: 3, profile) {
                logger.info("dns-ru health check OK")
                return
            }
            if await !wanted(profile, interrupted) { return }
            if await FakeDnsHealthCheck.probeProxyAliveByIP() { break }
            logger.warning("dns-ru health check: no answer, but the proxy is down too — not blaming dns-ru (round \(round) of 2)")
            if round == 2 { return }
            try? await Task.sleep(nanoseconds: 60 * NSEC_PER_SEC)
        }
        if await !wanted(profile, interrupted) { return }
        logger.warning("dns-ru health check FAILED — Russian names resolve through dns-direct this session; reloading")
        await SharedPreferences.ruDirectDnsFallback.set(true)
        do {
            try await profile.reloadService()
        } catch {
            logger.error("dns-ru fallback reload: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Connected, dns-ru in the running config, no fallback yet, and the app
    /// stayed in the foreground.
    private static func wanted(_ profile: ExtensionProfile, _ interrupted: @escaping @MainActor () -> Bool) async -> Bool {
        if await !isConnected(profile) { return false }
        if await interrupted() { return false }
        if await SharedPreferences.ruDirectDnsFallback.get() { return false }
        return await runningState("usesDnsRu", profile)
    }

    private static func isConnected(_ profile: ExtensionProfile) async -> Bool {
        await MainActor.run { profile.status.isConnectedStrict }
    }

    /// A flag of state.json, which the extension writes after every start and
    /// reload: usesDnsRu, usesFakeIp (FakeDnsHealthCheck). The macOS system
    /// extension keeps it out of the app's reach and is asked for it.
    static func runningState(_ key: String, _ profile: ExtensionProfile) async -> Bool {
        let data: Data?
        if Variant.useSystemExtension {
            data = await profile.ask(RussiaDirectRuntime.stateRequest, wait: 5)
        } else {
            data = try? Data(contentsOf: FilePath.sharedDirectory
                .appendingPathComponent(RussiaDirectRuntime.directoryName, isDirectory: true)
                .appendingPathComponent(RussiaDirectRuntime.stateFileName))
        }
        return flag(key, in: data)
    }

    static func flag(_ key: String, in data: Data?) -> Bool {
        guard let data, let state = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
        return (state[key] as? Bool) ?? false
    }

    /// A DNS query for a Russian name through the tunnel. True on an answer
    /// with an address.
    private static func probeDnsRu(attempts: Int, _ profile: ExtensionProfile) async -> Bool {
        for attempt in 1 ... attempts {
            if await !isConnected(profile) { return false }
            if let answer = await exchange(DoHResolver.buildDnsQuery(probeName), timeout: 5) {
                if !DoHResolver.parseDnsAnswers([UInt8](answer)).isEmpty { return true }
                logger.warning("dns-ru probe \(attempt)/\(attempts): no address in the answer")
            } else {
                logger.warning("dns-ru probe \(attempt)/\(attempts): no answer")
            }
            if attempt < attempts {
                try? await Task.sleep(nanoseconds: 1 * NSEC_PER_SEC)
            }
        }
        return false
    }

    /// One UDP exchange with the tun's DNS address; nil on no answer in time.
    private static func exchange(_ query: Data, timeout: TimeInterval) async -> Data? {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "vpn4tv.ru-direct.dns-check")
            let connection = NWConnection(host: NWEndpoint.Host(tunDns), port: 53, using: .udp)
            var finished = false
            // Everything below runs on `queue`, one at a time.
            func finish(_ data: Data?) {
                if finished { return }
                finished = true
                connection.cancel()
                continuation.resume(returning: data)
            }
            queue.asyncAfter(deadline: .now() + timeout) { finish(nil) }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.send(content: query, completion: .contentProcessed { error in
                        if error != nil {
                            finish(nil)
                            return
                        }
                        connection.receiveMessage { data, _, _, error in
                            finish(error == nil ? data : nil)
                        }
                    })
                case .failed, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }
}
