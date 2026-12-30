import Compression
import Foundation

// VPN4TV: the key pages of VPN Generator and its clones, as Android's
// converter/KeyPage.kt. What their customer is given instead of a key is a link
// to a page with instructions, with the key packed into the link itself:
// https://…/page.html?search=<data>, g19://open?search=<data>, g19://<data>,
// vgc://<data>, https://…/vgc://<data>. Taken for a subscription it gave a web
// page, and no key was added (2026-12-30).
//
// <data> is base58 of a gzip or zlib stream of JSON: `subscription` (links; the
// provider renews what they give), `protocol0` (the main server, or several:
// VLESS Reality over TCP), `shadowsocks`, `wireguard`. The main server is not in
// the subscription, and a refresh takes everything anew from the address of the
// key. So the address stays the page's link, and every download reads it again
// and puts the two together (SubscriptionInfo.fetch).
public struct KeyPage: Equatable {
    /// The link as it was given, without the words around it: the address of the key.
    public let address: String
    /// Nil: the page holds nothing but `links`.
    public let subscription: String?
    /// The page's own servers, as links ProxyParser reads.
    public let links: [String]
    /// «VPN_17_1700000000»: for a key whose subscription has no name of its own.
    public let name: String?

    /// The key page `text` links to; nil for everything else, which is read as
    /// before: a usual subscription may have ?search= too.
    public static func read(_ text: String) -> KeyPage? {
        guard text.contains("://") else { return nil }
        for form in forms {
            guard let match = form.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let whole = Range(match.range, in: text), let data = Range(match.range(at: 1), in: text),
                  let json = decode(String(text[data]))
            else { continue }
            return KeyPage(address: address(in: text, around: whole), json: json)
        }
        return nil
    }

    /// A line of a pasted text as what is to be added: a key page with a
    /// subscription as its address, one without as its servers, anything else
    /// as it is.
    static func unfold(_ line: String) -> [String] {
        guard let page = read(line) else { return [line] }
        return page.subscription == nil ? page.links : [page.address]
    }

    // MARK: - Reading

    private static let forms: [NSRegularExpression] = {
        let data = "([1-9A-HJ-NP-Za-km-z]{60,})(?![A-Za-z0-9])"
        return ["[?&]search=\(data)", "(?<![A-Za-z0-9+.-])(?!https?:)[A-Za-z][A-Za-z0-9+.-]{1,20}://\(data)"]
            .compactMap { try? NSRegularExpression(pattern: $0) }
    }()

    /// A usual key is some 660 characters, 640 bytes of JSON. The link comes
    /// from anybody: these end a «zip bomb».
    private static let maxData = 8000
    private static let maxJSON = 512 * 1024

    /// The match with everything up to the nearest space or quote on both sides.
    private static func address(in text: String, around match: Range<String.Index>) -> String {
        func ends(_ character: Character) -> Bool { character.isWhitespace || "\"'<>".contains(character) }
        var from = match.lowerBound
        var to = match.upperBound
        while from > text.startIndex, !ends(text[text.index(before: from)]) { from = text.index(before: from) }
        while to < text.endIndex, !ends(text[to]) { to = text.index(after: to) }
        return String(text[from ..< to])
    }

    private static func decode(_ data: String) -> [String: Any]? {
        guard data.utf8.count <= maxData, let packed = base58(data), let plain = unpack(packed),
              let json = (try? JSONSerialization.jsonObject(with: plain)) as? [String: Any]
        else { return nil }
        let held = ["subscription", "protocol0", "shadowsocks", "wireguard"].contains { json[$0].map { !($0 is NSNull) } ?? false }
        return held ? json : nil
    }

    private static let digits: [UInt8: UInt64] = {
        let alphabet = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
        return Dictionary(uniqueKeysWithValues: alphabet.utf8.enumerated().map { ($0.element, UInt64($0.offset)) })
    }()

    /// Five digits at a time, as many as leave room for a carry: one by one it is five times the work.
    private static func base58(_ text: String) -> Data? {
        var words: [UInt32] = [] // the least first
        let characters = Array(text.utf8)
        for start in stride(from: 0, to: characters.count, by: 5) {
            var part: UInt64 = 0
            var weight: UInt64 = 1
            for character in characters[start ..< min(start + 5, characters.count)] {
                guard let digit = digits[character] else { return nil }
                part = part * 58 + digit
                weight *= 58
            }
            var carry = part
            for index in words.indices {
                let sum = UInt64(words[index]) * weight + carry
                words[index] = UInt32(truncatingIfNeeded: sum)
                carry = sum >> 32
            }
            if carry > 0 { words.append(UInt32(carry)) }
        }
        var bytes = words.reversed().flatMap { word in (0 ..< 4).map { UInt8(truncatingIfNeeded: word >> (24 - 8 * $0)) } }
        // Packed data never begins with a zero byte, so none is lost here.
        bytes.removeFirst(bytes.prefix { $0 == 0 }.count)
        return Data(bytes)
    }

    /// gzip (RFC 1952) or zlib (RFC 1950): both a header before raw deflate, which is what Compression takes.
    private static func unpack(_ packed: Data) -> Data? {
        let bytes = [UInt8](packed)
        var start = 2
        if bytes.count > 18, bytes[0] == 0x1F, bytes[1] == 0x8B {
            let flags = bytes[3]
            start = 10
            if flags & 4 != 0 { // extra field
                guard bytes.count > start + 2 else { return nil }
                start += 2 + Int(bytes[start]) + Int(bytes[start + 1]) << 8
            }
            for flag in [UInt8(8), 16] where flags & flag != 0 { // file name, comment: up to a zero
                guard start < bytes.count, let end = bytes[start...].firstIndex(of: 0) else { return nil }
                start = end + 1
            }
            if flags & 2 != 0 { start += 2 }
        }
        guard start < bytes.count else { return nil }
        let deflate = Array(bytes[start...])
        var plain = [UInt8](repeating: 0, count: maxJSON + 1)
        let size = compression_decode_buffer(&plain, plain.count, deflate, deflate.count, nil, COMPRESSION_ZLIB)
        guard size > 0, size <= maxJSON else { return nil }
        return Data(plain[..<size])
    }

    // MARK: - The servers of the page

    private init(address: String, json: [String: Any]) {
        let name = json.obj("config").flatMap { Self.text($0, "name") }.map { String($0.prefix(60)) }
        let label = name ?? "VPN Generator"
        self.address = address
        self.name = name
        subscription = Self.many(json["subscription"]).compactMap { $0 as? String }.first {
            $0.range(of: "^https://[^\\s\"'<>]+$", options: .regularExpression) != nil
        }
        links = Self.realities(json, label) + Self.shadowsocks(json, label) + Self.awg(json, label)
    }

    /// As the page itself does it: without the spare ones (fallback), by their priority.
    private static func realities(_ json: [String: Any], _ label: String) -> [String] {
        let servers = many(json["protocol0"]).compactMap { $0 as? [String: Any] }.filter { !$0.bool("fallback") && text($0, "id") != nil }
        let sorted = servers.enumerated().sorted { one, other in
            let (first, second) = (one.element.int("priority"), other.element.int("priority"))
            return first == second ? one.offset < other.offset : first < second
        }
        let usable = sorted.compactMap { item in Self.endpoint(text(item.element, "address"), text(item.element, "port")).map { (item.element, $0) } }
        return usable.enumerated().map { index, item in
            let (server, endpoint) = item
            let query = Self.query([
                ("security", "reality"), ("encryption", "none"), ("headerType", "none"), ("fp", "chrome"), ("type", "tcp"),
                ("flow", "xtls-rprx-vision"), ("pbk", text(server, "publicKey")), ("sni", text(server, "serverName")), ("sid", text(server, "shortId")),
            ])
            return "vless://\(encoded(text(server, "id") ?? ""))@\(endpoint)?\(query)#\(encoded(index == 0 ? label : "\(label) \(index + 1)"))"
        }
    }

    private static func shadowsocks(_ json: [String: Any], _ label: String) -> [String] {
        guard let server = json.obj("shadowsocks"), let endpoint = Self.endpoint(text(server, "host"), text(server, "port")),
              let cipher = text(server, "cipher"), let password = text(server, "password")
        else { return [] }
        // The first bytes of the connection, Outline's way: not trimmed, it may be spaces and control characters.
        let prefix = server.obj("outline")?["prefix"] as? String ?? ""
        let secret = Data("\(cipher):\(password)".utf8).base64EncodedString()
        return ["ss://\(secret)@\(endpoint)\(prefix.isEmpty ? "" : "?prefix=\(encoded(prefix))")#\(encoded("\(label) SS"))"]
    }

    /// WireGuard with AmneziaWG's disguise only: a plain one does not get
    /// through in Russia and would only litter the list.
    private static func awg(_ json: [String: Any], _ label: String) -> [String] {
        guard let wireguard = json.obj("wireguard"), let own = wireguard.obj("Interface"), let peer = wireguard.obj("Peer") else { return [] }
        func set(_ key: String) -> String? { text(own, key) ?? text(peer, key) }
        func pair(_ one: String, _ two: String) -> String? {
            guard let first = set(one), let second = set(two) else { return nil }
            return "\(first)-\(second)"
        }
        // The words of our wg:// links (ProxyParser.parseWgUri): the sizes go in pairs.
        let disguise = [
            ("awg_jc", set("Jc")), ("fake_packets", pair("Jmin", "Jmax")), ("fake_packets_size", pair("S1", "S2")),
            ("awg_h1", set("H1")), ("awg_h2", set("H2")), ("awg_h3", set("H3")), ("awg_h4", set("H4")),
        ]
        let at = (text(peer, "Endpoint") ?? "").components(separatedBy: ":")
        guard at.count == 2, let endpoint = Self.endpoint(at[0], at[1]), let privateKey = text(own, "PrivateKey"),
              let publicKey = text(peer, "PublicKey"), disguise.contains(where: { $0.1 != nil })
        else { return [] }
        let addresses = (text(own, "Address") ?? "").components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ",")
        let query = Self.query([
            ("local_address", addresses), ("private_key", privateKey), ("peer_public_key", publicKey), ("server", at[0]), ("server_port", at[1]),
            ("pre_shared_key", text(peer, "PresharedKey")),
        ] + disguise)
        return ["wg://\(endpoint)?\(query)#\(encoded("\(label) AWG"))"]
    }

    private static func many(_ value: Any?) -> [Any] {
        guard let value, !(value is NSNull) else { return [] }
        return value as? [Any] ?? [value]
    }

    private static func text(_ json: [String: Any], _ key: String) -> String? {
        let text = json.str(key).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// «host:port» that can stand in a link; nil for anything a link would read as something else.
    private static func endpoint(_ host: String?, _ port: String?) -> String? {
        guard let host, host.range(of: "^[^\\s/@?#%\\\\]+$", options: .regularExpression) != nil,
              let number = port.flatMap({ Int($0) }), (1 ... 65535).contains(number)
        else { return nil }
        return host.contains(":") && !host.hasPrefix("[") ? "[\(host)]:\(number)" : "\(host):\(number)"
    }

    private static func query(_ params: [(String, String?)]) -> String {
        params.compactMap { key, value in value.map { "\(key)=\(encoded($0))" } }.joined(separator: "&")
    }

    private static let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private static func encoded(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: plain) ?? ""
    }
}
