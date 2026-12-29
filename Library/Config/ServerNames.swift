import Foundation

/// VPN4TV: a server's name as DNS and TLS take it. One seller hides a mark of the customer's in the address, 66
/// zero-width characters behind «.ru», and the lookup of such a name finds nothing (report L6MX28, 2026-12-29);
/// v2rayNG drops them too. National names go in their xn-- form. As Android ProxyParser.asciiHost and plainNames.
enum ServerNames {
    /// Where a server's settings, the core's and Xray's, hold a name: the address, the name in TLS, the Host header.
    private static let fields: Set<String> = ["server", "address", "server_name", "serverName", "host", "Host"]

    /// `ascii` for every name in the server; its title stays. A ready config of the core is not ours to change.
    static func plain(_ proxy: ProxyConfig) -> ProxyConfig {
        guard proxy.type != "singbox" else { return proxy }
        var plain = proxy
        plain.outbound = walk(proxy.outbound) as? [String: Any] ?? proxy.outbound
        plain.xrayOutbound = proxy.xrayOutbound.map { walk($0) as? [String: Any] ?? $0 }
        let server = ascii(proxy.server)
        guard server != proxy.server else { return plain }
        plain.server = server
        // The bridges for Outline and AmneziaWG get their settings as text, the name among it.
        plain.outlineUrl = proxy.outlineUrl?.replacingOccurrences(of: proxy.server, with: server)
        plain.awgIni = proxy.awgIni?.replacingOccurrences(of: proxy.server, with: server)
        return plain
    }

    private static func walk(_ node: Any) -> Any {
        if let object = node as? [String: Any] {
            return object.reduce(into: [String: Any]()) { result, entry in
                if fields.contains(entry.key), let name = entry.value as? String {
                    result[entry.key] = ascii(name)
                } else if fields.contains(entry.key), let names = entry.value as? [String] {
                    result[entry.key] = names.map(ascii)
                } else {
                    result[entry.key] = walk(entry.value)
                }
            }
        }
        if let array = node as? [[String: Any]] { return array.map { walk($0) } }
        return node
    }

    /// A plain name, as nearly all are, comes back as it is.
    static func ascii(_ name: String) -> String {
        if name.unicodeScalars.allSatisfy({ (0x21 ... 0x7E).contains($0.value) }) { return name }
        let seen = String(String.UnicodeScalarView(name.unicodeScalars.filter { $0.properties.generalCategory != .format }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCompatibilityMapping.lowercased()
            .replacingOccurrences(of: "\u{3002}", with: ".")
        return seen.split(separator: ".", omittingEmptySubsequences: false).map { label in
            label.unicodeScalars.allSatisfy(\.isASCII) ? String(label) : "xn--" + punycode(label.unicodeScalars.map(\.value))
        }.joined(separator: ".")
    }

    /// RFC 3492, section 6.3.
    private static func punycode(_ input: [UInt32]) -> String {
        let base = 36, tMin = 1, tMax = 26
        func digit(_ d: Int) -> Character { Character(UnicodeScalar(UInt8(d < 26 ? d + 97 : d - 26 + 48))) }
        func adapt(_ delta: Int, _ count: Int, first: Bool) -> Int {
            var delta = first ? delta / 700 : delta / 2, k = 0
            delta += delta / count
            while delta > ((base - tMin) * tMax) / 2 { delta /= base - tMin; k += base }
            return k + (base - tMin + 1) * delta / (delta + 38)
        }
        var output = String(String.UnicodeScalarView(input.filter { $0 < 0x80 }.compactMap(UnicodeScalar.init)))
        let basic = output.count
        var n: UInt32 = 0x80, delta = 0, bias = 72, handled = basic
        if basic > 0 { output.append("-") }
        while handled < input.count, let next = input.filter({ $0 >= n }).min() {
            delta += Int(next - n) * (handled + 1)
            n = next
            for c in input {
                if c < n { delta += 1 }
                guard c == n else { continue }
                var q = delta, k = base
                while true {
                    let t = min(max(k - bias, tMin), tMax)
                    if q < t { break }
                    output.append(digit(t + (q - t) % (base - t)))
                    q = (q - t) / (base - t)
                    k += base
                }
                output.append(digit(q))
                bias = adapt(delta, handled + 1, first: handled == basic)
                delta = 0
                handled += 1
            }
            delta += 1
            n += 1
        }
        return output
    }
}
