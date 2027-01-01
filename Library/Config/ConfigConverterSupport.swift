import Foundation

/// zlib (RFC 1950), for the vpn:// links of AmneziaVPN: AmneziaLinks.swift.
enum Zlib {}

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

// MARK: - A server link

/// VPN4TV: a server link taken apart: scheme://user@host:port/?query#name.
///
/// The rules are the same in all our programs (Android ProxyLink, desktop
/// parseProxyURI), and the library of samples (vpn4tv-key-samples) holds them to
/// it:
///  - «%D0%93» is decoded, a «%» that stands alone stays, a «+» is a plus
///    everywhere;
///  - the user ends at the last «@» before the query;
///  - a port that is none (no number, 0, above 65535) is 443, `port` says 0 for
///    it;
///  - several colons without brackets are an IPv6 address without a port;
///  - of a parameter given twice the first counts.
struct ProxyURI {
    /// The user part as it is written: naive and Shadowsocks cut it before they
    /// decode it.
    let rawUser: String?
    /// The address, an IPv6 one without its brackets; empty when there is none.
    let host: String
    /// The port, 0 for none.
    let port: Int
    /// The port as it is written. Hysteria2 links may carry a port list here
    /// («8443,9443,20000-40000»).
    let portText: String
    private let fragment: String
    let query: [String: String]

    var user: String? { rawUser.map(ProxyURI.percentDecode) }

    /// What the link calls its server; the address when it says nothing.
    var name: String {
        let name = ProxyURI.decodeName(fragment)
        return name.isEmpty ? host : name
    }

    init?(_ link: String) {
        guard let scheme = link.range(of: "://"), scheme.lowerBound > link.startIndex else { return nil }
        var rest = link[scheme.upperBound...]
        var fragment = ""
        if let hash = rest.firstIndex(of: "#") {
            fragment = String(rest[rest.index(after: hash)...])
            rest = rest[..<hash]
        }
        var query: [String: String] = [:]
        if let mark = rest.firstIndex(of: "?") {
            for pair in rest[rest.index(after: mark)...].split(separator: "&") {
                let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let key = ProxyURI.percentDecode(String(parts[0]))
                if query[key] == nil { query[key] = parts.count > 1 ? ProxyURI.percentDecode(String(parts[1])) : "" }
            }
            rest = rest[..<mark]
        }
        if let at = rest.lastIndex(of: "@") {
            rawUser = String(rest[..<at])
            rest = rest[rest.index(after: at)...]
        } else {
            rawUser = nil
        }
        let (host, portText) = ProxyURI.hostAndPort(String(rest.prefix { $0 != "/" })) ?? ("", "")
        self.host = ProxyURI.percentDecode(host)
        self.portText = portText
        port = ProxyURI.portNumber(portText)
        self.fragment = fragment
        self.query = query
    }

    /// The text without what nobody sees at its ends: spaces, a file's byte
    /// order mark, and the zero-width signs that come along when a link is copied
    /// from a page. With one of them in front a server was lost.
    static func bare(_ text: String) -> String { text.trimmingCharacters(in: unseen) }

    static let unseen = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}\u{200B}\u{200C}\u{200D}\u{200E}\u{200F}\u{2060}"))

    /// host, host:port, [ipv6] and [ipv6]:port in two; the port stays text. nil
    /// for an unclosed bracket.
    static func hostAndPort(_ text: String) -> (String, String)? {
        if text.hasPrefix("[") {
            guard let close = text.firstIndex(of: "]") else { return nil }
            let rest = text[text.index(after: close)...]
            return (String(text[text.index(after: text.startIndex) ..< close]), rest.hasPrefix(":") ? String(rest.dropFirst()) : "")
        }
        guard let colon = text.firstIndex(of: ":"), colon == text.lastIndex(of: ":") else { return (text, "") }
        return (String(text[..<colon]), String(text[text.index(after: colon)...]))
    }

    /// 1…65535, or 0 for anything else.
    static func portNumber(_ text: String) -> Int {
        guard !text.isEmpty, text.utf8.allSatisfy({ (0x30 ... 0x39).contains($0) }), let port = Int(text), (1 ... 65535).contains(port) else { return 0 }
        return port
    }

    /// Every run of «%XX» that is UTF-8, decoded; all the rest as it is written.
    static func percentDecode(_ text: String) -> String {
        let bytes = Array(text.utf8)
        guard bytes.contains(0x25) else { return text }
        func digit(_ i: Int) -> UInt8? {
            guard i < bytes.count else { return nil }
            switch bytes[i] {
            case 0x30 ... 0x39: return bytes[i] - 0x30
            case 0x41 ... 0x46: return bytes[i] - 0x37
            case 0x61 ... 0x66: return bytes[i] - 0x57
            default: return nil
            }
        }
        var result: [UInt8] = []
        var i = 0
        while i < bytes.count {
            var run: [UInt8] = []
            var end = i
            while end < bytes.count, bytes[end] == 0x25, let high = digit(end + 1), let low = digit(end + 2) {
                run.append(high << 4 | low)
                end += 3
            }
            if run.isEmpty {
                result.append(bytes[i])
                i += 1
            } else {
                result += String(bytes: run, encoding: .utf8) == nil ? Array(bytes[i ..< end]) : run
                i = end
            }
        }
        return String(decoding: result, as: UTF8.self)
    }

    /// A server's name. Some providers encode it twice.
    static func decodeName(_ text: String) -> String { percentDecode(percentDecode(text)) }
}

// MARK: - Base64

enum B64 {
    /// The text inside base64 of either alphabet, padded or not, on one line or
    /// many. nil for what is no base64; bytes that are no UTF-8 cost the
    /// characters they stand for, not the whole text.
    static func decodeToString(_ input: String) -> String? {
        var plain: [UInt8] = []
        for scalar in input.unicodeScalars where !ProxyURI.unseen.contains(scalar) {
            switch scalar {
            case "-": plain.append(0x2B)
            case "_": plain.append(0x2F)
            case "A" ... "Z", "a" ... "z", "0" ... "9", "+", "/", "=": plain.append(UInt8(scalar.value))
            default: return nil
            }
        }
        while plain.last == 0x3D { plain.removeLast() }
        guard !plain.isEmpty, plain.count % 4 != 1, !plain.contains(0x3D) else { return nil }
        plain += [UInt8](repeating: 0x3D, count: (4 - plain.count % 4) % 4)
        return Data(base64Encoded: Data(plain)).map { String(decoding: $0, as: UTF8.self) }
    }
}
