import Foundation

// VPN4TV: Swift port of com.vpn4tv.app.utils.DnsProber.
// Probes DnsProviders.dohProbeCandidates to find a DoH endpoint reachable and
// not MITM'd on the current ISP (RU TSPU intercepts Cloudflare DoT/DoH). Runs
// app-side before the tunnel starts; the result rewrites the sing-box DNS
// config (see ConfigTransforms.injectProbedDns).
//
// The candidates are asked all at once and the probe stops as soon as the
// order of preference settles both servers it chooses. The last result that
// found anything is kept in the app group: a connect takes it while it is
// fresh, and a probe that finds nothing at all falls back to it. Home probes
// again in the background while the tunnel is down; through the tunnel the
// probe would measure the VPN's exit, not the network dns-direct uses.
public enum DnsProber {
    /// The DoH endpoints (dohProbeCandidates) that answered, in preference
    /// order, and when. Only what decides the choice is known: the probe stops
    /// once the earlier candidates are settled.
    public struct DnsResult: Codable {
        public let passed: [String]
        public let at: TimeInterval

        var age: TimeInterval {
            Date().timeIntervalSince1970 - at
        }
    }

    private static let probeTimeout: TimeInterval = 3
    /// How long a result stands for a connect without probing again.
    private static let freshFor: TimeInterval = 10 * 60
    private static let cache = SharedPreferences.Preference<String>("vpn4tv_dns_probe", defaultValue: "")
    private static let gate = ProbeGate()

    /// For a start from the app: the cached result while it is fresh, else a
    /// new probe (probeTimeout at most), else the last one that found anything.
    public static func forStart() async -> DnsResult? {
        if let cached = await cached(), cached.age < freshFor {
            return cached
        }
        if let probed = await gate.probe() {
            return probed
        }
        return await cached()
    }

    /// Probe again unless the cached result is fresh. Call only while the
    /// tunnel is down.
    public static func refreshIfStale() async {
        if let cached = await cached(), cached.age < freshFor {
            return
        }
        _ = await gate.probe()
    }

    /// The last result that found anything, whatever its age.
    public static func cached() async -> DnsResult? {
        let raw = await cache.get()
        guard !raw.isEmpty, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(DnsResult.self, from: data)
    }

    /// One probe at a time; whoever asks while one runs gets its result.
    private actor ProbeGate {
        private var running: Task<DnsResult?, Never>?

        func probe() async -> DnsResult? {
            if let running {
                return await running.value
            }
            let task = Task { await DnsProber.probeAndStore() }
            running = task
            let result = await task.value
            running = nil
            return result
        }
    }

    private static func probeAndStore() async -> DnsResult? {
        guard let result = await probe() else {
            // Nothing answered: keep the last good result rather than nothing.
            return nil
        }
        if let data = try? JSONEncoder().encode(result), let text = String(data: data, encoding: .utf8) {
            await cache.set(text)
        }
        return result
    }

    /// Ask every candidate at once; stop as soon as dns-remote and dns-direct
    /// are settled (decided). Nil when nothing answered.
    private static func probe() async -> DnsResult? {
        let candidates = DnsProviders.dohProbeCandidates
        var outcome = [Bool?](repeating: nil, count: candidates.count)
        await withTaskGroup(of: (Int, Bool).self) { group in
            for (index, url) in candidates.enumerated() {
                group.addTask { (index, await probeDoH(url)) }
            }
            for await (index, ok) in group {
                outcome[index] = ok
                if decided(candidates, outcome) {
                    group.cancelAll()
                    break
                }
            }
        }
        let passed = candidates.indices.filter { outcome[$0] == true }.map { candidates[$0] }
        return passed.isEmpty ? nil : DnsResult(passed: passed, at: Date().timeIntervalSince1970)
    }

    /// Both choices follow from what is known: for each, the candidates ahead
    /// of its pick have all answered or failed.
    private static func decided(_ candidates: [String], _ outcome: [Bool?]) -> Bool {
        var remoteDone = false
        var directDone = false
        for (index, url) in candidates.enumerated() {
            guard let provider = provider(url), !provider.lastResort else { continue }
            guard let ok = outcome[index] else { return false }
            if ok {
                remoteDone = true
                if ipHost(url) != nil, provider.ipCertSan { directDone = true }
            }
            if remoteDone, directDone { return true }
        }
        return true
    }

    private static func probeDoH(_ dohUrl: String) async -> Bool {
        guard let url = URL(string: "\(dohUrl)?name=google.com&type=A") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = probeTimeout
        req.setValue("application/dns-json", forHTTPHeaderField: "Accept")
        do {
            let (_, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else { return false }
            // Any 2xx-4xx means reachable + not MITM'd (400 just = different JSON path).
            return (200 ..< 500).contains(http.statusCode)
        } catch { return false }
    }

    // MARK: - accessors on a result

    /// dns-remote's server: the first DoH endpoint that answered, never one of
    /// a last-resort (RU) provider. Nil: keep the generated one (DoH through
    /// the proxy).
    public static func remoteServer(_ r: DnsResult) -> String? {
        guard let url = r.passed.first(where: { provider($0)?.lastResort == false }) else { return nil }
        return String(url.dropFirst("https://".count)).components(separatedBy: "/").first
    }

    /// dns-direct (needs an IP: it has no bootstrap resolver): https to the
    /// first IP-hosted DoH endpoint with a certificate for the IP that
    /// answered, else plain DNS of the first provider that answered and has
    /// such IPs. Never a server that failed or was not probed, never a
    /// last-resort provider. Nil: keep the generated one.
    public static func directServer(_ r: DnsResult) -> (type: String, server: String)? {
        let passed = r.passed.filter { provider($0)?.lastResort == false }
        for url in passed {
            if let ip = ipHost(url), provider(url)?.ipCertSan == true {
                return ("https", ip)
            }
        }
        for url in passed {
            if let ip = provider(url)?.udpIps.first {
                return ("udp", ip)
            }
        }
        return nil
    }

    private static func provider(_ dohUrl: String) -> DnsProviders.Provider? {
        DnsProviders.providers.first { $0.dohUrls.contains(dohUrl) }
    }

    private static func ipHost(_ url: String) -> String? {
        let host = String(url.dropFirst("https://".count)).components(separatedBy: "/").first ?? ""
        return host.range(of: "^\\d+\\.\\d+\\.\\d+\\.\\d+$", options: .regularExpression) != nil ? host : nil
    }
}
