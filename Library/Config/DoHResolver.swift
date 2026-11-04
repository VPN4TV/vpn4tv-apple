import Foundation

// VPN4TV: Swift port of the DoH resolver in com.vpn4tv.app.converter.HwidService
// (resolveAllViaDoH / tryResolveDoHWire / tryResolveDoHJson / buildDnsQuery /
// parseDnsAnswers). Resolves a hostname to A records by walking
// DnsProviders.resolutionEndpoints (RFC 8484 wireformat first, then Google-style
// JSON API), off the tunnel via URLSession. A-records only (parity with Android).
public enum DoHResolver {

    /// Resolve `hostname` to IPv4 addresses; first endpoint that answers wins.
    /// VPN4TV: endpoints in `preferred` (the DNS probe's, which answered on this
    /// network) are asked first.
    public static func resolveAll(_ hostname: String, preferred: [String] = []) async -> [String] {
        let endpoints = DnsProviders.resolutionEndpoints.filter { preferred.contains($0.url) }
            + DnsProviders.resolutionEndpoints.filter { !preferred.contains($0.url) }
        for ep in endpoints {
            if Task.isCancelled { return [] }
            let ips = ep.wire ? await tryWire(ep.url, hostname) : await tryJSON(ep.url, hostname)
            if !ips.isEmpty { return ips }
        }
        return []
    }

    // MARK: - pre-resolution of server names (HwidService.preResolveHosts)

    /// VPN4TV: answers older than this are asked again; younger ones are taken
    /// as they are, so a reconnect does not resolve every server again.
    private static let freshFor: TimeInterval = 6 * 3600
    private static let maxInFlight = 4
    private static let cache = SharedPreferences.Preference<String>("vpn4tv_dns_prefetch", defaultValue: "")

    private struct CachedAnswer: Codable {
        let ips: [String]
        let at: TimeInterval
    }

    /// VPN4TV: Swift port of HwidService.preResolveHosts. Resolve `hosts`
    /// through the DoH chain, `maxInFlight` at a time, within `budget` seconds.
    /// A fresh cached answer is taken without asking; a host that does not
    /// resolve in time gets its last known answer, whatever its age (a server's
    /// address rarely moves, while a blocked resolver gives nothing at all).
    /// With `network` off, only the cache. Never throws; returns what it has.
    public static func preResolve(_ hosts: [String], budget: TimeInterval, network: Bool = true, preferred: [String] = []) async -> [String: [String]] {
        let unique = Array(Set(hosts))
        if unique.isEmpty { return [:] }
        var stored = await loadCache()
        let now = Date().timeIntervalSince1970
        var result: [String: [String]] = [:]
        var toResolve: [String] = []
        for host in unique {
            if let cached = stored[host], network == false || now - cached.at < freshFor {
                result[host] = cached.ips
            } else if network {
                toResolve.append(host)
            }
        }
        if toResolve.isEmpty { return result }

        let resolved = await resolveWithin(budget, toResolve, preferred: preferred)
        for (host, ips) in resolved {
            result[host] = ips
            stored[host] = CachedAnswer(ips: ips, at: now)
        }
        for host in toResolve where result[host] == nil {
            if let cached = stored[host] { result[host] = cached.ips }
        }
        if !resolved.isEmpty { await saveCache(stored) }
        NSLog("[VPN4TV] preResolve: \(result.count)/\(unique.count) resolved (\(toResolve.count) queried, \(resolved.count) answered)")
        return result
    }

    /// What resolves of `hosts` within `budget` seconds; the rest is given up.
    private static func resolveWithin(_ budget: TimeInterval, _ hosts: [String], preferred: [String]) async -> [String: [String]] {
        await withTaskGroup(of: (String, [String])?.self) { group in
            var queue = hosts[...]
            var inFlight = 0
            while inFlight < maxInFlight, let host = queue.popFirst() {
                group.addTask { (host, await resolveAll(host, preferred: preferred)) }
                inFlight += 1
            }
            // The deadline: a child that answers nil.
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(budget * 1_000_000_000))
                return nil
            }
            var out: [String: [String]] = [:]
            while inFlight > 0, let item = await group.next() {
                guard let item else { break }
                let (host, ips) = item
                inFlight -= 1
                if !ips.isEmpty { out[host] = ips }
                if let next = queue.popFirst() {
                    group.addTask { (next, await resolveAll(next, preferred: preferred)) }
                    inFlight += 1
                }
            }
            group.cancelAll()
            return out
        }
    }

    private static func loadCache() async -> [String: CachedAnswer] {
        let raw = await cache.get()
        guard !raw.isEmpty, let data = raw.data(using: .utf8) else { return [:] }
        return (try? JSONDecoder().decode([String: CachedAnswer].self, from: data)) ?? [:]
    }

    private static func saveCache(_ stored: [String: CachedAnswer]) async {
        guard let data = try? JSONEncoder().encode(stored), let text = String(data: data, encoding: .utf8) else { return }
        await cache.set(text)
    }

    public static func resolveOne(_ hostname: String) async -> String? {
        await resolveAll(hostname).first
    }

    // MARK: - transports

    private static func tryJSON(_ dohUrl: String, _ hostname: String) async -> [String] {
        guard let url = URL(string: "\(dohUrl)?name=\(hostname)&type=A") else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        req.setValue("application/dns-json", forHTTPHeaderField: "Accept")
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let answers = json["Answer"] as? [[String: Any]] else { return [] }
            return answers.compactMap { ($0["type"] as? Int) == 1 ? ($0["data"] as? String) : nil }
                .filter { !$0.isEmpty }
        } catch { return [] }
    }

    private static func tryWire(_ dohUrl: String, _ hostname: String) async -> [String] {
        let q = base64URLNoPad(buildDnsQuery(hostname))
        guard let url = URL(string: "\(dohUrl)?dns=\(q)") else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        req.setValue("application/dns-message", forHTTPHeaderField: "Accept")
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            return parseDnsAnswers([UInt8](data))
        } catch { return [] }
    }

    // MARK: - wireformat

    /// Minimal DNS query: one A question, RD set.
    static func buildDnsQuery(_ hostname: String) -> Data {
        var out = [UInt8]()
        let id = Int.random(in: 0 ... 0xFFFF)
        out.append(UInt8(id >> 8)); out.append(UInt8(id & 0xFF))
        out.append(0x01); out.append(0x00)          // flags: RD
        out.append(0x00); out.append(0x01)          // QDCOUNT = 1
        out.append(contentsOf: [UInt8](repeating: 0, count: 6)) // AN/NS/AR = 0
        for label in hostname.trimmingCharacters(in: CharacterSet(charactersIn: ".")).split(separator: ".") {
            let bytes = Array(label.utf8)
            out.append(UInt8(bytes.count))
            out.append(contentsOf: bytes)
        }
        out.append(0x00)                            // root label
        out.append(0x00); out.append(0x01)          // QTYPE = A
        out.append(0x00); out.append(0x01)          // QCLASS = IN
        return Data(out)
    }

    /// Extract all A-record IPs from a DNS wireformat response (handles 0xC0 compression pointers).
    static func parseDnsAnswers(_ msg: [UInt8]) -> [String] {
        var ips: [String] = []
        guard msg.count >= 12 else { return ips }
        let qdCount = (Int(msg[4]) << 8) | Int(msg[5])
        let anCount = (Int(msg[6]) << 8) | Int(msg[7])
        var p = 12
        func skipName() {
            while p < msg.count {
                let b = Int(msg[p])
                if b == 0 { p += 1; return }
                if b >= 0xC0 { p += 2; return }
                p += 1 + b
            }
        }
        for _ in 0 ..< qdCount { skipName(); p += 4 }
        for _ in 0 ..< anCount {
            skipName()
            if p + 10 > msg.count { return ips }
            let type = (Int(msg[p]) << 8) | Int(msg[p + 1])
            let rdLen = (Int(msg[p + 8]) << 8) | Int(msg[p + 9])
            p += 10
            if type == 1, rdLen == 4, p + 4 <= msg.count {
                ips.append("\(msg[p]).\(msg[p + 1]).\(msg[p + 2]).\(msg[p + 3])")
            }
            p += rdLen
        }
        return ips
    }

    private static func base64URLNoPad(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
