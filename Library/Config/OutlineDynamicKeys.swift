import Foundation
import Network

/// Outline dynamic access keys (ssconf://).
///
/// The provider rotates servers behind such a key, so resolving it once — which
/// the backend used to do — hands the user a snapshot that goes stale. Outline's
/// own clients fetch the key before connecting; so do we, right before the
/// bridges start.
///
/// This runs inside the network extension, which is where the bridge lives and
/// where network access exists at that moment. The last key that worked is kept
/// in the shared app group, so a blocked or dead key host falls back to it
/// instead of leaving the user with a dead endpoint.
///
/// Support case of 2026-11-24 (Android 5.6.7, the same design): the key's host
/// was frozen at the TLS handshake by most Russian home ISPs, the key had never
/// been fetched, so its server was left without a bridge. The app said
/// "Connected", every connection through that server was refused at the
/// bridge's port, and nothing in the log said why. What becomes of each key is
/// now an Outcome the extension writes to the log and acts on (servers left
/// without a key are taken out of the groups for the session; with none left
/// the start stops with the reason). As Android OutlineDynamicKeys and
/// OutlineKeyCheck. The link itself is the key: it never goes to a log, only
/// its host.
///
/// The keys that did not come are fetched again 5 and 20 s after the start,
/// through the core and out through the server in use, where a key host blocked
/// on the user's network is often reachable (Android does it through its tun).
/// The extension's own connections do not ride its tunnel, so the core gets a
/// SOCKS5 entry on loopback for the session (`Entry`) with a password of its
/// own: without one any process on the device could go out through our server
/// and learn its address, the leak BridgeAuth closed for the bridges. The
/// fetch goes there through the system's proxy settings, which carry a password
/// from macOS 14, iOS 17 and tvOS 17; older systems go without it.
public enum OutlineDynamicKeys {
    /// How long a start waits for a key when the last one that worked is there to fall back on.
    static let waitWithEarlier: TimeInterval = 6
    /// How long it waits when there is none (the start watchdog allows 45 s).
    static let waitWithoutEarlier: TimeInterval = 20
    /// The pauses before the fetches after the start (at 5 and at 20 s): the
    /// first lets "auto" test its servers. As Android and the desktop client.
    static let againPauses: [TimeInterval] = [5, 15]
    /// Whether this system can fetch through the core's entry (`Entry.session`).
    static var canFetchAgain: Bool {
        if #available(macOS 14.0, iOS 17.0, tvOS 17.0, *) { return true }
        return false
    }
    private static let cachePrefix = "vpn4tv.outlineKey."

    public enum State: String, Sendable {
        /// The key came (the same as before or a new one).
        case fetched
        /// It did not; the last one that worked is used.
        case kept
        /// It did not, and none ever did: the endpoint has no server.
        case none
    }

    /// What became of one dynamic key. `host` is the key's host (never its
    /// path, which is the secret); `port` is the endpoint's as the app passed
    /// it, the one the core's socks outbound dials; `reason` says why it was
    /// not fetched; `changed` is true when a fetched key differs from the one kept.
    public struct Outcome: Equatable, Sendable {
        public let host: String
        public let port: Int
        public let state: State
        public let reason: String?
        public let changed: Bool
    }

    /// The sidecar with every key filled in that came or was kept, and what became of each dynamic key.
    public struct Resolution: Sendable {
        public let sidecar: String
        public let outcomes: [Outcome]
    }

    /// One fetch: the key as a SIP002 link, or why there is none.
    struct Fetch: Sendable {
        let url: String?
        let error: String?
    }

    /// The sidecar without the endpoints that still have no key: a dynamic key that
    /// could not be fetched and never was before. Nil when none is left. The core
    /// takes an empty url for no Shadowsocks at all, i.e. a plain direct dialer, so
    /// such an endpoint would carry traffic past the VPN with the real address, and
    /// 'auto' tends to pick it, the direct path being the fastest. Without its
    /// listener the socks outbound is refused and urltest marks it dead. Every
    /// endpoint names its own port, so dropping one moves no other.
    static func dropUnresolved(_ outlineJSON: String) -> String? {
        guard var root = JSON.object(outlineJSON), let endpoints = root["endpoints"] as? [[String: Any]] else {
            return outlineJSON
        }
        let usable = endpoints.filter {
            !(($0["url"] as? String) ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        }
        for endpoint in endpoints where !usable.contains(where: { $0["port"] as? Int == endpoint["port"] as? Int }) {
            NSLog("[VPN4TV] outline endpoint on port \(endpoint["port"] ?? "?") has no key yet, left out")
        }
        if usable.isEmpty { return nil }
        if usable.count == endpoints.count { return outlineJSON }
        root["endpoints"] = usable
        return BridgeAuth.serialize(root) ?? outlineJSON
    }

    /// Fetch every dynamic key in the outline sidecar at once, each waited for
    /// `waitWithEarlier` when a key that worked before is cached and
    /// `waitWithoutEarlier` when none is. Never throws: a key that does not
    /// come keeps the cached one.
    public static func resolve(_ outlineJSON: String) async -> Resolution {
        await resolve(
            outlineJSON, waitWithEarlier: waitWithEarlier, waitWithoutEarlier: waitWithoutEarlier,
            fetch: { await fetchKey($0, $1, session: .shared) }, cache: store
        )
    }

    /// The keys of the endpoints on `onlyPorts` again, after the start, through
    /// the core's `Entry`, each waited for `waitWithoutEarlier`. The other
    /// endpoints stay as they are in `outlineJSON`.
    @available(macOS 14.0, iOS 17.0, tvOS 17.0, *)
    static func resolveAgain(_ outlineJSON: String, onlyPorts: Set<Int>, through entry: Entry) async -> Resolution {
        let session = entry.session()
        defer { session.finishTasksAndInvalidate() }
        return await resolve(
            outlineJSON, onlyPorts: onlyPorts, waitWithEarlier: waitWithoutEarlier, waitWithoutEarlier: waitWithoutEarlier,
            fetch: { await fetchKey($0, $1, session: session) }, cache: store
        )
    }

    static func resolve(
        _ outlineJSON: String,
        onlyPorts: Set<Int>? = nil,
        waitWithEarlier: TimeInterval,
        waitWithoutEarlier: TimeInterval,
        fetch: @escaping @Sendable (String, TimeInterval) async -> Fetch,
        cache: UserDefaults?
    ) async -> Resolution {
        guard let data = outlineJSON.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var endpoints = root["endpoints"] as? [[String: Any]],
              endpoints.contains(where: { ($0["dynamicUrl"] as? String)?.isEmpty == false })
        else {
            return Resolution(sidecar: outlineJSON, outcomes: [])
        }

        struct Job: Sendable {
            let index: Int
            let dynamicURL: String
            let previous: String
        }
        let jobs = endpoints.indices.compactMap { index -> Job? in
            guard let dynamicURL = endpoints[index]["dynamicUrl"] as? String, !dynamicURL.isEmpty else { return nil }
            if let onlyPorts, !onlyPorts.contains((endpoints[index]["port"] as? Int) ?? 0) { return nil }
            let own = ((endpoints[index]["url"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
            let previous = cache?.string(forKey: cachePrefix + dynamicURL) ?? own
            return Job(index: index, dynamicURL: dynamicURL, previous: previous)
        }
        let results = await withTaskGroup(of: (Int, Fetch).self) { group in
            for job in jobs {
                let limit = job.previous.isEmpty ? waitWithoutEarlier : waitWithEarlier
                group.addTask { (job.index, await fetchWithin(job.dynamicURL, limit, fetch)) }
            }
            var out: [Int: Fetch] = [:]
            for await (index, result) in group {
                out[index] = result
            }
            return out
        }

        var changed = false
        var outcomes: [Outcome] = []
        for job in jobs {
            let result = results[job.index] ?? Fetch(url: nil, error: "unknown error")
            let port = (endpoints[job.index]["port"] as? Int) ?? 0
            let host = host(job.dynamicURL)
            let url: String
            if let fetched = result.url {
                cache?.set(fetched, forKey: cachePrefix + job.dynamicURL)
                url = fetched
                outcomes.append(Outcome(host: host, port: port, state: .fetched, reason: nil, changed: fetched != job.previous))
            } else if !job.previous.isEmpty {
                url = job.previous
                outcomes.append(Outcome(host: host, port: port, state: .kept, reason: result.error ?? "unknown error", changed: false))
            } else {
                outcomes.append(Outcome(host: host, port: port, state: .none, reason: result.error ?? "unknown error", changed: false))
                continue
            }
            if endpoints[job.index]["url"] as? String != url {
                endpoints[job.index]["url"] = url
                changed = true
            }
        }
        guard changed else { return Resolution(sidecar: outlineJSON, outcomes: outcomes) }

        var updated = root
        updated["endpoints"] = endpoints
        guard let out = try? JSONSerialization.data(withJSONObject: updated),
              let text = String(data: out, encoding: .utf8)
        else {
            return Resolution(sidecar: outlineJSON, outcomes: outcomes)
        }
        return Resolution(sidecar: text, outcomes: outcomes)
    }

    /// The fetch, or "no answer" when it is not back within `seconds`; it is cancelled then.
    private static func fetchWithin(
        _ url: String, _ seconds: TimeInterval, _ fetch: @escaping @Sendable (String, TimeInterval) async -> Fetch
    ) async -> Fetch {
        await withTaskGroup(of: Fetch?.self) { group in
            group.addTask { await fetch(url, seconds) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? Fetch(url: nil, error: "no answer in \(Int(seconds)) s")
        }
    }

    static func fetchKey(_ urlString: String, _ seconds: TimeInterval, session: URLSession) async -> Fetch {
        guard let url = URL(string: urlString) else { return Fetch(url: nil, error: "not a link") }
        var request = URLRequest(url: url)
        request.timeoutInterval = seconds
        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) {
                return Fetch(url: nil, error: "HTTP \(http.statusCode)")
            }
            guard let key = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return Fetch(url: nil, error: "the answer is not a key")
            }
            guard let link = shadowsocksURL(from: key, name: url.host ?? "Outline") else {
                return Fetch(url: nil, error: "the key has no server, port, password or method")
            }
            return Fetch(url: link, error: nil)
        } catch {
            return Fetch(url: nil, error: shortReason(error))
        }
    }

    /// The key's host for the lines support reads: "ssconf://keys.example/abc" → "keys.example".
    static func host(_ dynamicURL: String) -> String {
        URL(string: dynamicURL)?.host ?? "?"
    }

    /// Why a fetch failed, short and without the link or addresses:
    /// "NSURLErrorDomain -1001: The request timed out."
    static func shortReason(_ error: Error) -> String {
        let nsError = error as NSError
        let text = "\(nsError.domain) \(nsError.code): \(nsError.localizedDescription)"
        let short = String(withoutAddresses(withoutLinks(text)).prefix(160))
        return short.isEmpty ? "unknown error" : short
    }

    private static let link = try! NSRegularExpression(pattern: #"\b[a-zA-Z][a-zA-Z0-9+.-]*://\S+"#)
    private static let ipv4 = try! NSRegularExpression(pattern: #"(?<![\d.])\d{1,3}(?:\.\d{1,3}){3}(?![\d.])"#)
    private static let ipv6 = try! NSRegularExpression(pattern: #"\[?(?:[0-9a-fA-F]{0,4}:){2,7}[0-9a-fA-F]{0,4}(?:%[\w.-]+)?\]?"#)

    static func withoutLinks(_ text: String) -> String {
        link.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "<link>")
    }

    /// Addresses out, ports kept: "1.2.3.4:443" → "<address>:443".
    static func withoutAddresses(_ text: String) -> String {
        let v4 = ipv4.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "<address>")
        var out = ""
        var last = v4.startIndex
        for match in ipv6.matches(in: v4, range: NSRange(v4.startIndex..., in: v4)) {
            guard let range = Range(match.range, in: v4) else { continue }
            let found = v4[range]
            out += v4[last ..< range.lowerBound]
            out += found.hasSuffix(":") && !found.hasSuffix("::") ? String(found) : "<address>"
            last = range.upperBound
        }
        out += v4[last...]
        return out
    }

    /// The line support reads for one key; `again`: the fetch after the start.
    static func line(_ outcome: Outcome, again: Bool = false) -> String {
        let head = "outline key from \(outcome.host) (port \(outcome.port))" + (again ? ", again after the start" : "")
        switch outcome.state {
        case .fetched:
            return "\(head): fetched" + (outcome.changed ? ", a new one" : "")
        case .kept:
            return "\(head): not fetched (\(outcome.reason ?? "unknown error")), the last one that worked is used"
        case .none:
            return "\(head): not fetched (\(outcome.reason ?? "unknown error")), none ever was: this server is left out"
        }
    }

    /// The tags of the core's socks outbounds that dial an endpoint left without a key.
    static func deadTags(config: String, outcomes: [Outcome]) -> Set<String> {
        let ports = Set(outcomes.filter { $0.state == .none }.map(\.port))
        guard !ports.isEmpty, let outbounds = JSON.object(config)?["outbounds"] as? [[String: Any]] else { return [] }
        return Set(outbounds.filter {
            $0.str("type") == "socks" && $0.str("server") == BridgePorts.socksHost && ports.contains($0.int("server_port"))
        }.map { $0.str("tag") })
    }

    /// The config with the `dead` servers taken out of "select" and "auto" for
    /// this session, so neither the automatic choice nor a choice made by hand
    /// lands on a server whose every connection is refused: the core keeps the
    /// choice in its cache file and falls back to the default ("auto") when the
    /// chosen server is not in the group, without forgetting it for a later
    /// start whose key comes. Nil when no server would be left: the start stops
    /// with the reason instead. The config as it is when `dead` is empty or the
    /// groups are not ours.
    static func withoutServers(_ dead: Set<String>, config: String) -> String? {
        guard !dead.isEmpty, var root = JSON.object(config), var outbounds = root["outbounds"] as? [[String: Any]] else {
            return config
        }
        var alive: Int?
        for index in outbounds.indices {
            let tag = outbounds[index].str("tag")
            guard (tag == "select" && outbounds[index].str("type") == "selector") ||
                (tag == "auto" && outbounds[index].str("type") == "urltest"),
                let members = outbounds[index]["outbounds"] as? [String]
            else { continue }
            let kept = members.filter { !dead.contains($0) }
            if tag == "auto" { alive = kept.count }
            outbounds[index]["outbounds"] = kept
        }
        guard let alive else { return config }
        if alive == 0 { return nil }
        root["outbounds"] = outbounds
        return BridgeAuth.serialize(root) ?? config
    }

    /// What the bridge runs with now: `old` with the outcomes of a fetch after
    /// the start in place of those of the same ports.
    static func merged(_ old: [Outcome], with new: [Outcome]) -> [Outcome] {
        let byPort = Dictionary(new.map { ($0.port, $0) }, uniquingKeysWith: { $1 })
        return old.map { byPort[$0.port] ?? $0 }
    }

    /// The core's SOCKS5 entry for the fetch after the start: on loopback, on
    /// a port free when it is drawn, with a user and password of its own per
    /// start. Nobody else knows them, so it is no way out for other processes.
    struct Entry: Sendable, Equatable {
        static let tag = "vpn4tv-outline-key"
        let port: Int
        let username: String
        let password: String

        /// Nil when no port could be had.
        static func fresh() -> Entry? {
            guard let port = freeLoopbackPort() else { return nil }
            return Entry(port: port, username: BridgeAuth.randomHex(8), password: BridgeAuth.randomHex(24))
        }

        /// A session whose every connection goes through the entry and never
        /// around it.
        @available(macOS 14.0, iOS 17.0, tvOS 17.0, *)
        func session() -> URLSession {
            var proxy = ProxyConfiguration(socksv5Proxy: .hostPort(
                host: NWEndpoint.Host(BridgePorts.socksHost),
                port: NWEndpoint.Port(integerLiteral: UInt16(clamping: port))
            ))
            proxy.applyCredential(username: username, password: password)
            proxy.allowFailover = false
            let configuration = URLSessionConfiguration.ephemeral
            configuration.proxyConfigurations = [proxy]
            return URLSession(configuration: configuration)
        }
    }

    /// The config with `entry` in: a socks inbound with its user, and a rule
    /// ahead of all the others that sends what comes in there to "select", the
    /// server in use, so neither Russia direct nor any other rule takes it out
    /// past the servers. Nil when the config has no "select" group of ours.
    static func withEntry(_ entry: Entry, config: String) -> String? {
        guard var root = JSON.object(config),
              let outbounds = root["outbounds"] as? [[String: Any]],
              outbounds.contains(where: { $0.str("tag") == "select" && $0.str("type") == "selector" })
        else { return nil }
        var inbounds = root["inbounds"] as? [[String: Any]] ?? []
        inbounds.append([
            "type": "socks",
            "tag": Entry.tag,
            "listen": BridgePorts.socksHost,
            "listen_port": entry.port,
            "users": [["username": entry.username, "password": entry.password]],
        ])
        root["inbounds"] = inbounds
        var route = root["route"] as? [String: Any] ?? [:]
        var rules = route["rules"] as? [Any] ?? []
        rules.insert(["inbound": [Entry.tag], "action": "route", "outbound": "select"], at: 0)
        route["rules"] = rules
        root["route"] = route
        return BridgeAuth.serialize(root)
    }

    /// A loopback port nothing listens on now: the system's pick for a socket
    /// bound to port 0, which the core binds next.
    static func freeLoopbackPort() -> Int? {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socket >= 0 else { return nil }
        defer { close(socket) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr(BridgePorts.socksHost)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socket, $0, length) == 0 && getsockname(socket, $0, &length) == 0
            }
        }
        let port = Int(UInt16(bigEndian: address.sin_port))
        return bound && port > 0 ? port : nil
    }

    /// SIP002, the shape the outline bridge already takes.
    private static func shadowsocksURL(from key: [String: Any], name: String) -> String? {
        guard let server = key["server"] as? String, !server.isEmpty,
              let port = key["server_port"] as? Int, port > 0,
              let password = key["password"] as? String, !password.isEmpty,
              let method = key["method"] as? String, !method.isEmpty
        else {
            NSLog("[VPN4TV] dynamic key is missing required fields")
            return nil
        }
        let userInfo = Data("\(method):\(password)".utf8).base64EncodedString()
        let host = server.contains(":") ? "[\(server)]" : server
        var query = ""
        if let prefix = key["prefix"] as? String, !prefix.isEmpty {
            var components = URLComponents()
            components.queryItems = [URLQueryItem(name: "prefix", value: prefix)]
            query = "?" + (components.percentEncodedQuery ?? "")
        }
        let tag = name.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? name
        return "ss://\(userInfo)@\(host):\(port)\(query)#\(tag)"
    }

    // The app group is what the extension and the app share; a plain file write
    // from the extension would not be visible to the app.
    private static var store: UserDefaults? {
        UserDefaults(suiteName: FilePath.groupName)
    }
}
