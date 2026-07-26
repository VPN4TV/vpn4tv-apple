import Foundation

// VPN4TV: Swift port of com.vpn4tv.app.utils.DnsProber.
// Probes DnsProviders.dohProbeCandidates to find a DoH endpoint reachable and
// not MITM'd on the current ISP (RU TSPU intercepts Cloudflare DoT/DoH). Runs
// app-side before the tunnel starts; the winner rewrites the sing-box DNS config
// (see ConfigTransforms.injectProbedDns).
public enum DnsProber {
    public struct DnsResult {
        public let dohUrl: String
        public let udpServer: String
        public let dohWorks: Bool
    }

    private static let probeTimeout: TimeInterval = 3

    /// Probe all DoH candidates; first reachable wins. UDP fallback = first
    /// registry IP (Android accepts UDP unconditionally — ISPs rarely MITM
    /// plain UDP:53). Returns a result usable by the config transforms.
    public static func probe() async -> DnsResult {
        var bestDoh: String?
        for url in DnsProviders.dohProbeCandidates where await probeDoH(url) {
            bestDoh = url; break
        }
        let doh = bestDoh ?? "https://8.8.8.8/dns-query"
        let udp = DnsProviders.udpCandidates.first ?? "8.8.8.8"
        return DnsResult(dohUrl: doh, udpServer: udp, dohWorks: bestDoh != nil)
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

    public static func dohServer(_ r: DnsResult) -> String {
        String(r.dohUrl.dropFirst("https://".count)).components(separatedBy: "/").first ?? "8.8.8.8"
    }

    /// IP serving DoH on /dns-query with a cert valid for the raw IP (dns-direct
    /// needs an IP — no bootstrap resolver). nil when no DoH endpoint worked.
    public static func dohCapableIp(_ r: DnsResult) -> String? {
        guard r.dohWorks else { return nil }
        let host = dohServer(r)
        if host.range(of: "^[0-9.]+$", options: .regularExpression) != nil { return host }
        if DnsProviders.dohCapableIps.contains(r.udpServer) { return r.udpServer }
        return DnsProviders.preferredDohIp
    }
}
