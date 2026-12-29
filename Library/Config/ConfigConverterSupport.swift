import Compression
import Foundation

// zlib (RFC 1950) inflate for the AmneziaVPN vpn:// payload. Apple's
// COMPRESSION_ZLIB is raw DEFLATE (RFC 1951), so skip the 2-byte zlib header;
// the trailing adler32 is ignored by the decoder.
enum Zlib {
    static func inflate(_ data: Data, expectedSize: Int) -> Data? {
        guard data.count > 2 else { return nil }
        let deflate = data.subdata(in: 2 ..< data.count)
        let cap = max(expectedSize, 8192)
        var dst = Data(count: cap)
        let n = dst.withUnsafeMutableBytes { (dstPtr: UnsafeMutableRawBufferPointer) -> Int in
            deflate.withUnsafeBytes { (srcPtr: UnsafeRawBufferPointer) -> Int in
                guard let d = dstPtr.bindMemory(to: UInt8.self).baseAddress,
                      let s = srcPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(d, cap, s, deflate.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard n > 0 else { return nil }
        return dst.prefix(n)
    }
}

// VPN4TV: support helpers for the Swift port of the Android config converter.
// JSON is modeled as [String: Any] / [Any] (order-insensitive; sing-box parses
// any key order) and serialized with JSONSerialization.

// MARK: - JSON helpers

enum JSON {
    /// Pretty-printed JSON string for a dictionary or array. Returns "" on failure.
    static func string(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]),
              let s = String(data: data, encoding: .utf8)
        else { return "" }
        return s
    }

    /// Parse a JSON string into [String: Any]; nil if not an object.
    static func object(_ s: String) -> [String: Any]? {
        guard let data = s.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let dict = obj as? [String: Any]
        else { return nil }
        return dict
    }
}

// Convenience accessors mirroring org.json opt* on [String: Any].
extension Dictionary where Key == String, Value == Any {
    func str(_ k: String, _ def: String = "") -> String { (self[k] as? String) ?? ((self[k] as? NSNumber)?.stringValue ?? def) }
    func int(_ k: String, _ def: Int = 0) -> Int {
        if let i = self[k] as? Int { return i }
        if let n = self[k] as? NSNumber { return n.intValue }
        if let s = self[k] as? String, let i = Int(s) { return i }
        return def
    }
    func bool(_ k: String, _ def: Bool = false) -> Bool {
        if let b = self[k] as? Bool { return b }
        if let n = self[k] as? NSNumber { return n.boolValue }
        return def
    }
    func obj(_ k: String) -> [String: Any]? { self[k] as? [String: Any] }
    func arr(_ k: String) -> [Any]? { self[k] as? [Any] }
    func objArr(_ k: String) -> [[String: Any]]? { (self[k] as? [Any])?.compactMap { $0 as? [String: Any] } }
}

// MARK: - URI parsing (android.net.Uri.parse equivalent for proxy links)

/// Minimal proxy-URI parser: scheme://[user[:pass]]@host[:port][/path][?query][#fragment].
/// Handles the fields ProxyParser needs (userInfo raw+decoded, host, port,
/// fragment, query params). Not a full RFC 3986 parser — targeted at proxy links.
struct ProxyURI {
    var scheme: String = ""
    var userInfoEncoded: String? = nil
    var host: String? = nil
    var port: Int = -1
    /// Port text as written. Hysteria2 links may carry a port list here
    /// ("8443,9443,20000-40000"), which leaves `port` at -1.
    var portSpec: String? = nil
    var fragment: String? = nil          // percent-decoded
    var query: [String: String] = [:]    // percent-decoded keys/values

    var userInfo: String? { userInfoEncoded.map { $0.removingPercentEncoding ?? $0 } }

    static func parse(_ raw: String) -> ProxyURI? {
        var s = raw
        var u = ProxyURI()
        guard let schemeRange = s.range(of: "://") else { return nil }
        u.scheme = String(s[s.startIndex..<schemeRange.lowerBound])
        s = String(s[schemeRange.upperBound...])

        // fragment
        if let hashIdx = s.firstIndex(of: "#") {
            let frag = String(s[s.index(after: hashIdx)...])
            u.fragment = frag.removingPercentEncoding ?? frag
            s = String(s[s.startIndex..<hashIdx])
        }
        // query
        if let qIdx = s.firstIndex(of: "?") {
            let q = String(s[s.index(after: qIdx)...])
            for pair in q.split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let key = String(kv[0]).removingPercentEncoding ?? String(kv[0])
                let val = kv.count > 1 ? (String(kv[1]).removingPercentEncoding ?? String(kv[1])) : ""
                if !key.isEmpty { u.query[key] = val }
            }
            s = String(s[s.startIndex..<qIdx])
        }
        // userinfo@authority
        if let atIdx = s.lastIndex(of: "@") {
            u.userInfoEncoded = String(s[s.startIndex..<atIdx])
            s = String(s[s.index(after: atIdx)...])
        }
        // a path ends the authority: "host:8443/?sni=…" keeps its port
        if let slashIdx = s.firstIndex(of: "/") {
            s = String(s[s.startIndex..<slashIdx])
        }
        // host:port ([ipv6]:port supported)
        if let (h, spec) = ProxyURI.splitHostPortSpec(s) {
            // Encoded like the rest of a link: «пример.рф» may stand as %D0%BF…, and Android's Uri decodes it as well.
            u.host = h.isEmpty ? nil : (h.removingPercentEncoding ?? h)
            u.portSpec = spec
            u.port = spec.flatMap { Int($0) } ?? -1
        } else {
            // VPN4TV: empty, or an unclosed "[": no host, the link is dropped
            // as on Android (the raw text was a name that never resolves).
            u.host = nil
        }
        return u
    }

    /// host:port or [ipv6]:port → (host, port|-1)
    static func splitHostPort(_ s: String) -> (String, Int)? {
        guard let (host, spec) = splitHostPortSpec(s) else { return nil }
        return (host, spec.flatMap { Int($0) } ?? -1)
    }

    /// host:port or [ipv6]:port → (host, port text as written|nil)
    static func splitHostPortSpec(_ s: String) -> (String, String?)? {
        if s.isEmpty { return nil }
        if s.hasPrefix("[") {
            guard let close = s.firstIndex(of: "]") else { return nil }
            let host = String(s[s.index(after: s.startIndex)..<close])
            let after = s.index(after: close)
            if after < s.endIndex, s[after] == ":" {
                return (host, String(s[s.index(after: after)...]))
            }
            return (host, nil)
        }
        // VPN4TV: as Android, one ':' separates host and port; more than one
        // without brackets is an IPv6 address with no port (RFC 3986 brackets
        // a v6 host that has one), so 2001:db8::abcd stays whole.
        if let colon = s.lastIndex(of: ":"), s.firstIndex(of: ":") == colon {
            return (String(s[s.startIndex..<colon]), String(s[s.index(after: colon)...]))
        }
        return (s, nil)
    }
}

// MARK: - Base64 (matches Android Base64 tolerant decode used by ProxyParser)

enum B64 {
    /// Decode standard or URL-safe base64, with or without padding. Returns nil on failure.
    static func decodeToString(_ input: String) -> String? {
        decode(input).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func decode(_ input: String) -> Data? {
        // Subscriptions often come wrapped at 76 columns; Data(base64Encoded:)
        // rejects any whitespace, and base64 itself never contains it.
        var s = String(input.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
        s = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        // pad to multiple of 4
        let rem = s.count % 4
        if rem == 2 { s += "==" } else if rem == 3 { s += "=" } else if rem == 1 { return nil }
        return Data(base64Encoded: s)
    }
}
