import Foundation

// VPN4TV: Swift port of com.vpn4tv.app.utils.DnsProviders.
// Single source of truth for every DNS resolver the app knows about.
// Ordering = preference; survivors of the latest RKN purge come first
// (2026-07: Google + Cloudflare DoH killed the same day, Quad9 alive → Quad9 leads).
public enum DnsProviders {

    public struct Provider {
        let name: String
        /// RFC 8484 wireformat endpoints (/dns-query). IP-hosted need no bootstrap.
        let dohUrls: [String]
        /// Google-style JSON API endpoints (legacy extra fallbacks).
        let jsonUrls: [String]
        /// Plain UDP:53 resolver IPs.
        let udpIps: [String]
        /// DoH cert carries IP SANs → the raw IP is usable as a sing-box https DNS server.
        let ipCertSan: Bool
        /// RU-jurisdiction: NEVER in the in-app chain, nor picked by the probe
        /// (no use probing it). (Russia direct's dns-ru asks Yandex for Russian
        /// names only, outside the tunnel: RussiaDirectLists.dnsRuServer, not
        /// this registry.)
        let lastResort: Bool
        init(name: String, dohUrls: [String], jsonUrls: [String] = [], udpIps: [String] = [], ipCertSan: Bool = false, lastResort: Bool = false) {
            self.name = name; self.dohUrls = dohUrls; self.jsonUrls = jsonUrls
            self.udpIps = udpIps; self.ipCertSan = ipCertSan; self.lastResort = lastResort
        }
    }

    public static let providers: [Provider] = [
        Provider(name: "quad9",
                 dohUrls: ["https://9.9.9.9/dns-query", "https://149.112.112.112/dns-query"],
                 udpIps: ["9.9.9.9", "149.112.112.112"], ipCertSan: true),
        Provider(name: "adguard",
                 dohUrls: ["https://dns.adguard-dns.com/dns-query"],
                 jsonUrls: ["https://dns.adguard-dns.com/resolve"]),
        Provider(name: "google",
                 dohUrls: ["https://8.8.8.8/dns-query", "https://dns.google/dns-query"],
                 jsonUrls: ["https://dns.google/resolve"],
                 udpIps: ["8.8.8.8", "8.8.4.4"], ipCertSan: true),
        Provider(name: "cloudflare",
                 dohUrls: ["https://1.0.0.1/dns-query", "https://1.1.1.1/dns-query"],
                 jsonUrls: ["https://one.one.one.one/dns-query"],
                 udpIps: ["1.1.1.1"], ipCertSan: true),
        Provider(name: "yandex",
                 dohUrls: ["https://dns.yandex.net/dns-query"],
                 udpIps: ["77.88.8.8"], lastResort: true),
    ]

    /// One resolution attempt: wire = RFC 8484 binary, else JSON API.
    public struct Endpoint { public let url: String; public let wire: Bool }

    /// DoH URLs for the reachability probe (DnsProber): every provider but the
    /// last-resort ones, which it would never pick.
    public static let dohProbeCandidates: [String] = providers.filter { !$0.lastResort }.flatMap { $0.dohUrls }

    /// Plain-UDP fallback IPs, preference order.
    public static let udpCandidates: [String] = providers.flatMap { $0.udpIps }

    /// DNS servers for the Outline and AmneziaWG bridges to find their own servers
    /// with (see BridgeDns): every IP of the first provider, then the first IP of
    /// each other one, so losing a provider costs one step. Never a last-resort
    /// (RU) resolver: a bridge server's name is exactly the query not to hand it.
    public static let bridgeDnsServers: [String] =
        providers.filter { !$0.lastResort && !$0.udpIps.isEmpty }
            .enumerated().flatMap { i, p in i == 0 ? p.udpIps : Array(p.udpIps.prefix(1)) }

    /// IPs safe to use as a sing-box `https` DNS server address.
    public static let dohCapableIps: Set<String> = Set(
        providers.filter { $0.ipCertSan }.flatMap { p in p.udpIps + p.dohUrls.compactMap { ipHost($0) } }
    )

    /// Preferred IP for dns-direct when the probe winner isn't IP-hosted.
    public static let preferredDohIp: String =
        providers.first { $0.ipCertSan }?.dohUrls.compactMap { ipHost($0) }.first ?? "9.9.9.9"

    /// In-app resolution chain: wireformat on every non-last-resort DoH endpoint,
    /// then the JSON APIs as extra fallbacks.
    public static let resolutionEndpoints: [Endpoint] =
        providers.filter { !$0.lastResort }.flatMap { p in p.dohUrls.map { Endpoint(url: $0, wire: true) } }
        + providers.filter { !$0.lastResort }.flatMap { p in p.jsonUrls.map { Endpoint(url: $0, wire: false) } }

    private static func ipHost(_ url: String) -> String? {
        let host = String(url.dropFirst("https://".count)).components(separatedBy: "/").first ?? ""
        return host.range(of: "^\\d+\\.\\d+\\.\\d+\\.\\d+$", options: .regularExpression) != nil ? host : nil
    }
}
