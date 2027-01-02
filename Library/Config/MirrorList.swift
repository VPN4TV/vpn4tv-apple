import CryptoKit
import Foundation

// VPN4TV: more doors to our key server, for networks where api.vpn4tv.com and
// bell.a4e.ar are both closed.
//
// Their addresses are not in the app: a signed list of them lies in three
// places that nobody can close without closing much else (Firestore, jsDelivr,
// Google Storage), so a new door needs a line in the list and no release. The
// list holds only the doors beside the two the app knows by itself, which stay
// first. As Mirrors.kt on Android.
public struct MirrorList: Sendable, Equatable {
    /// One door.
    public struct Mirror: Sendable, Equatable {
        /// Stands in place of https://api.vpn4tv.com.
        public let base: String
        public let host: String
        /// For a name that DNS does not find.
        public let addresses: [String]
    }

    /// The newest list has the greatest.
    public let number: Int64
    public let mirrors: [Mirror]
    /// Where else the list is to be looked for.
    public let places: [String]
    public let byReserve: Bool
    /// As it came, with its signature.
    public let data: String
    public let signature: String

    static let ownPlaces = [
        "https://firestore.googleapis.com/v1/projects/static-files-519114/databases/(default)/documents/m/list",
        // «fastly», not «cdn»: the latter may come from Cloudflare, where api.vpn4tv.com stands, and go with it.
        "https://fastly.jsdelivr.net/gh/VPN4TV/net-config@main/m.json",
        "https://storage.googleapis.com/static-files-519114/m.json",
    ]

    /// The two keys a list may be signed with. The second one is for the day the first is lost or stolen.
    struct Keys: Sendable {
        let main: String
        let reserve: String

        static let own = Keys(
            main: "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAETHzlY5G9NE59oHHHpB7wEtJxHRm/oppFbrUK5HFP6HzQWGbVgnpCWZKcfB6btyAyAB76XQbM+hA1G3kyIVOK4Q==",
            reserve: "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEhip2aphLY/a1z3hG4AeBPYqDXWiars2ZR9A0W1fCWDR/qzkbIha6Pr2FctTveC+f4TZI0cbuWduye4778JbnNA=="
        )
    }

    // The newest list on the day of the build, so that a fresh installation in
    // a closed network has it at once. A script writes it before a release.
    // mirror list: begin
    static let builtInData =
        "eyJzZXEiOjE3OTg0Njc3MDIsImhvc3RzIjpbeyJ1IjoiaHR0cHM6Ly9zdGF0aWMuYTRlLmFyIiwiaXAiOlsiMjEzLjEwOS4xNDcu" +
        "MzIiXX1dLCJsaXN0cyI6WyJodHRwczovL2ZpcmVzdG9yZS5nb29nbGVhcGlzLmNvbS92MS9wcm9qZWN0cy9zdGF0aWMtZmlsZXMt" +
        "NTE5MTE0L2RhdGFiYXNlcy8oZGVmYXVsdCkvZG9jdW1lbnRzL20vbGlzdCIsImh0dHBzOi8vZmFzdGx5LmpzZGVsaXZyLm5ldC9n" +
        "aC9WUE40VFYvbmV0LWNvbmZpZ0BtYWluL20uanNvbiIsImh0dHBzOi8vc3RvcmFnZS5nb29nbGVhcGlzLmNvbS9zdGF0aWMtZmls" +
        "ZXMtNTE5MTE0L20uanNvbiJdfQ"
    static let builtInSignature =
        "MEQCIDCRRp2z1ttlOXFkJZgSbbHNcW8mV-LvN8yFD3cLNfrSAiAwJ_JnyAKxJvvlBJZyAWboxpkK1Jzdf3WUZ4yQXt_8Fg"
    // mirror list: end

    static let builtIn = check(data: builtInData, signature: builtInSignature)

    private static let mostItems = 50

    /// The file in whatever its place wraps it in: Firestore has it as a text inside a document, its quotes escaped.
    static func find(in answer: String, keys: Keys = .own) -> MirrorList? {
        let pattern = #"\{\\?"v\\?":1,\\?"d\\?":\\?"([A-Za-z0-9_-]+)\\?",\\?"s\\?":\\?"([A-Za-z0-9_-]+)\\?"\}"#
        guard let envelope = try? NSRegularExpression(pattern: pattern),
              let found = envelope.firstMatch(in: answer, range: NSRange(answer.startIndex..., in: answer)),
              let data = Range(found.range(at: 1), in: answer), let signature = Range(found.range(at: 2), in: answer)
        else { return nil }
        return check(data: String(answer[data]), signature: String(answer[signature]), keys: keys)
    }

    /// The list in `data` if `signature` is one of either key over its text as it stands; nil otherwise.
    static func check(data: String, signature: String, keys: Keys = .own) -> MirrorList? {
        let byReserve: Bool
        if isSigned(data, signature, by: keys.main) {
            byReserve = false
        } else if isSigned(data, signature, by: keys.reserve) {
            byReserve = true
        } else {
            return nil
        }
        guard let bytes = decode(data), let json = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] else { return nil }
        return read(json, byReserve: byReserve, data: data, signature: signature)
    }

    private static func isSigned(_ data: String, _ signature: String, by key: String) -> Bool {
        guard !data.isEmpty, let der = Data(base64Encoded: key), let sign = decode(signature),
              let own = try? P256.Signing.PublicKey(derRepresentation: der),
              let parsed = try? P256.Signing.ECDSASignature(derRepresentation: sign)
        else { return false }
        return own.isValidSignature(parsed, for: Data(data.utf8))
    }

    /// Base64 for links, without its «=».
    private static func decode(_ text: String) -> Data? {
        var plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        plain += String(repeating: "=", count: (4 - plain.count % 4) % 4)
        return Data(base64Encoded: plain)
    }

    /// What is not understood is passed over, one by one: a later server may write more than this app knows.
    private static func read(_ json: [String: Any], byReserve: Bool, data: String, signature: String) -> MirrorList? {
        guard let number = (json["seq"] as? NSNumber)?.int64Value, number > 0 else { return nil }
        let mirrors: [Mirror] = ((json["hosts"] as? [Any]) ?? []).prefix(mostItems).compactMap { entry in
            guard let item = entry as? [String: Any], let base = base(of: item["u"] as? String), let host = URL(string: base)?.host else { return nil }
            return Mirror(base: base, host: host.lowercased(), addresses: texts(item["ip"]).filter(isAddress))
        }
        return MirrorList(
            number: number, mirrors: mirrors, places: texts(json["lists"]).filter { link($0) != nil },
            byReserve: byReserve, data: data, signature: signature
        )
    }

    private static func texts(_ value: Any?) -> [String] {
        ((value as? [Any]) ?? []).prefix(mostItems).compactMap { $0 as? String }
    }

    private static func isAddress(_ text: String) -> Bool {
        var address = in_addr()
        return inet_pton(AF_INET, text, &address) == 1
    }

    /// An https address that is one, or nil.
    private static func link(_ text: String) -> URLComponents? {
        guard let parts = URLComponents(string: text), parts.scheme == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.fragment == nil else { return nil }
        return parts
    }

    /// The beginning of a door's addresses: a name, a port and a path if there are any, no slash at the end.
    private static func base(of text: String?) -> String? {
        guard var base = text, link(base).map({ $0.query == nil }) == true else { return nil }
        while base.hasSuffix("/") { base.removeLast() }
        return base
    }

    /// The list to go by, of the one the app has and those it has just
    /// received. The newest wins; but a list signed with the reserve key wins
    /// over any of the main one, and once the app has one it takes no other: a
    /// stolen main key is taken back so, whatever number its thief writes.
    static func choose(_ have: MirrorList?, _ received: [MirrorList]) -> MirrorList? {
        // The one the app has comes first and gives way to a higher number only: the same list again changes nothing.
        let all = [have].compactMap { $0 } + received
        let reserve = all.filter(\.byReserve)
        return (reserve.isEmpty ? all : reserve).reduce(nil) { best, list in
            guard let best, best.number >= list.number else { return list }
            return best
        }
    }

    /// When the list may be asked for again: 10 minutes after a success; after a failure 30 s, twice as long each time, 10 minutes at most.
    static func pause(afterFailures failures: Int) -> TimeInterval {
        failures == 0 ? 600 : min(30 * pow(2, Double(min(failures - 1, 10))), 600)
    }
}
