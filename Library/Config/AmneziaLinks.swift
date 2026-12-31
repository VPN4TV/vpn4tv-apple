import Compression
import Foundation

/// VPN4TV: links that carry a whole AmneziaWG config.
///
///     awg://<base64url of the .conf>[#<name>]    our subscription, one line per server; amneziawg:// is the same
///                                                link under the name Incy gives it
///     vpn://<base64url>[#<name>]                 AmneziaVPN: 4 bytes of length + zlib JSON; 3x-ui: the .conf itself
///
/// The .conf goes to the bridge as it is, with every key of AmneziaWG 1.0 to 3.1: the version is in its keys, and
/// this code never asks for it. Port of Android's AmneziaLinks.kt; the desktop has the same (amneziaLinks.ts).
enum AmneziaLinks {
    /// What a vpn:// link holds: a .conf for the bridge, or the Xray JSON of an xray container.
    enum VPNContent {
        case config(String)
        case xray([String: Any], name: String)
    }

    private struct Link {
        let bytes: Data
        let name: String
    }

    private static let maxJSONBytes = 16 * 1024 * 1024

    static func isAwgLink(_ line: String) -> Bool { hasScheme(line, "awg") || hasScheme(line, "amneziawg") }
    static func isVPNLink(_ line: String) -> Bool { hasScheme(line, "vpn") }

    private static func hasScheme(_ line: String, _ scheme: String) -> Bool {
        line.range(of: scheme + "://", options: [.caseInsensitive, .anchored]) != nil
    }

    static func looksLikeWgIni(_ text: String) -> Bool {
        let low = text.lowercased()
        guard low.contains("[interface]"), low.contains("privatekey") else { return false }
        return low.contains("[peer]") || low.contains("publickey")
    }

    /// The .conf of an awg:// link with the name of the server as its first line; nil when it is not one.
    static func awgConfig(_ uri: String) -> String? { split(uri).flatMap(plainConfig) }

    /// `dns1`, `dns2`: for the places AmneziaVPN leaves for its own servers, when the link names none.
    static func vpnContent(_ uri: String, dns1: String, dns2: String) -> VPNContent? {
        guard let link = split(uri) else { return nil }
        guard let root = amneziaJSON(link.bytes) else { return plainConfig(link).map { .config($0) } }
        let name = [oneLine(root.str("description")), oneLine(root.str("hostName")), "AmneziaVPN"].first { !$0.isEmpty }!
        let all = root.objArr("containers") ?? []
        let byDefault = root.str("defaultContainer")
        let containers = all.filter { $0.str("container") == byDefault } + all.filter { $0.str("container") != byDefault }
        for container in containers {
            guard let wireguard = container.obj("awg") ?? container.obj("wg") ?? container.obj("wireguard"),
                  let lastConfig = JSON.object(wireguard.str("last_config")) else { continue }
            let config = lastConfig.str("config")
            if config.isEmpty { continue }
            let filled = config
                .replacingOccurrences(of: "$PRIMARY_DNS", with: root.str("dns1", dns1))
                .replacingOccurrences(of: "$SECONDARY_DNS", with: root.str("dns2", dns2))
            return .config(named(withMTU(filled, lastConfig.str("mtu")), name))
        }
        // An amnezia-xray container carries a full Xray JSON.
        for container in containers {
            if let xray = container.obj("xray"), let json = JSON.object(xray.str("last_config")) {
                return .xray(json, name: name)
            }
        }
        return nil
    }

    /// A name in one line: a line break in it would bring a line of its own into the config, another Endpoint.
    private static func oneLine(_ name: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in name.unicodeScalars {
            let value = scalar.value
            let breaks = value < 0x20 || (0x7F ... 0x9F).contains(value) || value == 0x2028 || value == 0x2029
            scalars.append(breaks ? " " : scalar)
        }
        return String(scalars).trimmingCharacters(in: .whitespaces)
    }

    private static func named(_ config: String, _ name: String) -> String {
        name.isEmpty ? config : "# \(name)\n\(config)"
    }

    private static func split(_ uri: String) -> Link? {
        let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let scheme = trimmed.range(of: "://") else { return nil }
        let rest = trimmed[scheme.upperBound...]
        let hash = rest.firstIndex(of: "#")
        let body = (hash.map { rest[..<$0] } ?? rest).trimmingCharacters(in: .whitespaces)
        guard body.range(of: "^[A-Za-z0-9+/_-]+={0,2}$", options: .regularExpression) != nil else { return nil }
        var standard = body.replacingOccurrences(of: "=", with: "")
            .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard standard.count % 4 != 1 else { return nil }
        standard += String(repeating: "=", count: (4 - standard.count % 4) % 4)
        guard let bytes = Data(base64Encoded: standard) else { return nil }
        // "+" stays a plus; a name that does not decode stays as it is written.
        let fragment = hash.map { String(rest[rest.index(after: $0)...]) } ?? ""
        return Link(bytes: bytes, name: oneLine(fragment.removingPercentEncoding ?? fragment))
    }

    /// Without a byte order mark: our line with the name goes in front of the text. Nil when it is not UTF-8.
    private static func plainConfig(_ link: Link) -> String? {
        guard var text = String(data: link.bytes, encoding: .utf8) else { return nil }
        if text.unicodeScalars.first == "\u{FEFF}" { text.unicodeScalars.removeFirst() }
        return looksLikeWgIni(text) ? named(text, link.name) : nil
    }

    /// AmneziaVPN's JSON: after 4 bytes of its length, or without compression. The length is a hint only (000000ff in
    /// some keys) and a check: a multi-gigabyte one is a page of HTML or another random body.
    private static func amneziaJSON(_ bytes: Data) -> [String: Any]? {
        let head = bytes.prefix(4).reduce(0) { $0 << 8 | Int($1) }
        if bytes.count >= 5, (1 ... maxJSONBytes).contains(head),
           let inflated = Zlib.inflateAll(Data(bytes.dropFirst(4)), limit: maxJSONBytes) {
            return String(data: inflated, encoding: .utf8).flatMap(JSON.object)
        }
        guard let text = String(data: bytes, encoding: .utf8),
              text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") else { return nil }
        return JSON.object(text)
    }

    /// AmneziaVPN keeps the MTU beside the config. Without it the bridge takes 1420, and full packets break up.
    private static func withMTU(_ config: String, _ mtu: String) -> String {
        guard mtu.range(of: "^[0-9]{3,5}$", options: .regularExpression) != nil else { return config }
        var lines = config.components(separatedBy: "\n")
        let hasOwn = lines.contains { $0.range(of: "^\\s*MTU\\s*=", options: [.regularExpression, .caseInsensitive]) != nil }
        guard !hasOwn, let head = lines.firstIndex(where: {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare("[Interface]") == .orderedSame
        }) else { return config }
        lines.insert("MTU = \(mtu)" + (lines[head].hasSuffix("\r") ? "\r" : ""), at: head + 1)
        return lines.joined(separator: "\n")
    }
}

extension Zlib {
    /// The whole stream, whatever its length says, nil when it is not zlib or longer than `limit`.
    static func inflateAll(_ data: Data, limit: Int) -> Data? {
        // Apple's COMPRESSION_ZLIB is raw DEFLATE: without the 2-byte zlib header.
        guard data.count > 2, data[data.startIndex] & 0x0F == 8 else { return nil }
        let deflate = [UInt8](data.dropFirst(2))
        let destination = UnsafeMutablePointer<UInt8>.allocate(capacity: 16 * 1024)
        defer { destination.deallocate() }
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { return nil }
        defer { compression_stream_destroy(stream) }
        var output = Data()
        return deflate.withUnsafeBufferPointer { source -> Data? in
            stream.pointee.src_ptr = source.baseAddress!
            stream.pointee.src_size = source.count
            while true {
                stream.pointee.dst_ptr = destination
                stream.pointee.dst_size = 16 * 1024
                let status = compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let count = 16 * 1024 - stream.pointee.dst_size
                output.append(destination, count: count)
                switch status {
                case COMPRESSION_STATUS_END: return output
                case COMPRESSION_STATUS_OK where count > 0 && output.count <= limit: continue
                default: return nil
                }
            }
        }
    }
}
