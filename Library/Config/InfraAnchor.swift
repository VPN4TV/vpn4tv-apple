import Foundation
import Network

// VPN4TV: Swift port of the infra anchor in com.vpn4tv.app.converter.HwidService
// (openConnectionWithDnsFallback / infraPinnedConnection / endpointsWithMirror).
// Last-resort reachability for OUR endpoints when DNS is fully blocked: connect
// to bell's static IP with TLS SNI + cert validated against bell.a4e.ar (not the
// raw IP) — URLSession can't set SNI≠host, so this uses NWConnection.
// NOTE: runtime-verify on a real DNS-blocked network; unverifiable in the simulator.
public enum InfraAnchor {
    static let ip = "152.53.207.6"
    static let sni = "bell.a4e.ar"
    static let hosts: Set<String> = ["api.vpn4tv.com", "bell.a4e.ar"]
    /// VPN4TV: how long the anchor may sit in .waiting (no route, refused)
    /// before it counts as failed instead of running out the whole timeout.
    private static let waitingGrace: TimeInterval = 5
    /// VPN4TV: api.vpn4tv.com before its bell mirror gets two tries of this
    /// long each, a hard limit for the whole request, as Android 5.4.4 (54402):
    /// where api is blocked, the full wait kept the start on it for minutes
    /// while the mirror answers at once on the same networks.
    static let quickTimeout: TimeInterval = 5
    static let quickAttempts = 2
    /// VPN4TV: one door of ours when there are more behind it: where all of
    /// them are closed, the next should not wait half a minute.
    static let doorTimeout: TimeInterval = 15
    /// For the mirrors of the signed list together, when neither of our two addresses has answered.
    private static let doorsTotal: TimeInterval = 45
    private static let quickSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = quickTimeout
        config.timeoutIntervalForResource = quickTimeout
        return URLSession(configuration: config)
    }()

    /// api.vpn4tv.com → bell.a4e.ar mirror (bell proxies the same paths).
    public static func mirror(_ url: String) -> String {
        url.replacingOccurrences(of: "//api.vpn4tv.com/", with: "//bell.a4e.ar/")
    }

    /// A subscription under its main address: the bot's page for a computer
    /// gives the mirror's. Kept so, the key had no other way when the mirror
    /// did not answer (`mirror` leads only there), and the same subscription
    /// under the main address became a second key.
    public static func canonical(_ url: String) -> String {
        let mirrored = "https://bell.a4e.ar/configs/"
        guard url.lowercased().hasPrefix(mirrored) else { return url }
        return "https://api.vpn4tv.com/configs/" + url.dropFirst(mirrored.count)
    }

    /// A key of our server, by any of its addresses.
    public static func isOurs(_ link: String?) -> Bool {
        link.flatMap { rest(of: $0) } != nil
    }

    /// What of a link stays the same at every door of our key server, «/configs/…»; nil for a link that is not ours.
    static func rest(of urlString: String) -> String? {
        guard let parts = URLComponents(string: urlString), parts.scheme == "https", let host = parts.host?.lowercased(), hosts.contains(host) else { return nil }
        return (parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath) + (parts.percentEncodedQuery.map { "?\($0)" } ?? "")
    }

    /// VPN4TV: an HTTP answer from any step of the chain: the status, the
    /// headers (names in lower case) and the body.
    public struct Response {
        public let status: Int
        public let headers: [String: String]
        public let body: Data
        /// VPN4TV: where it came from, the mirror's address when that one answered (`fetch`).
        public private(set) var url = ""

        public init(status: Int, headers: [String: String], body: Data) {
            self.status = status
            self.headers = headers
            self.body = body
        }

        fileprivate func from(_ url: String) -> Response {
            var answer = self
            answer.url = url
            return answer
        }

        public var isSuccess: Bool { (200 ..< 300).contains(status) }

        public func header(_ name: String) -> String? {
            headers[name.lowercased()]
        }
    }

    /// The ways a request goes, replaced in tests.
    struct Ways: Sendable {
        var session: @Sendable (_ url: String, _ headers: [String: String], _ timeout: TimeInterval) async throws -> Response = { url, headers, timeout in
            try await InfraAnchor.urlSessionGet(url, headers: headers, timeout: timeout, session: timeout <= InfraAnchor.quickTimeout ? InfraAnchor.quickSession : .shared)
        }
        /// To `address` with the link's own name in TLS.
        var address: @Sendable (_ url: String, _ address: String, _ headers: [String: String], _ timeout: TimeInterval) async throws -> Response = { url, address, headers, timeout in
            try await InfraAnchor.connectionGet(url, address: address, headers: headers, timeout: timeout)
        }
        var mirrors: Mirrors = .shared
        var pause: UInt64 = NSEC_PER_SEC
        /// Told once, and only when the answer did not come straight from the link: who failed, how, and whether it came at last.
        var note: (@Sendable (_ line: String, _ came: Bool) -> Void)?
    }

    /// The link without what is secret in it.
    static func shown(_ urlString: String) -> String {
        guard let parts = URLComponents(string: urlString), let scheme = parts.scheme, let host = parts.host else { return "the link" }
        return "\(scheme)://\(host)/…"
    }

    /// Why a request failed, in a few words without addresses: the same words as in the reports of our desktop programs.
    static func reason(_ error: Error, _ timeout: TimeInterval) -> String {
        switch (error as? URLError)?.code {
        case .timedOut: return "no answer in \(Int(timeout)) s"
        case .cannotFindHost, .dnsLookupFailed: return "the name is not found"
        case .cannotConnectToHost: return "the connection is refused"
        case .networkConnectionLost: return "the connection is reset"
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: return "no way to the network"
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
             .serverCertificateHasUnknownRoot, .clientCertificateRejected, .clientCertificateRequired: return "the certificate or the TLS handshake"
        case let code?: return "error \(code.rawValue)"
        case nil: break
        }
        switch error as? NWError {
        case let .posix(code):
            switch code {
            case .ECONNREFUSED: return "the connection is refused"
            case .ECONNRESET, .EPIPE: return "the connection is reset"
            case .ENETUNREACH, .EHOSTUNREACH, .ENETDOWN: return "no way to the network"
            case .ETIMEDOUT: return "the connection timed out"
            default: return "error \(code.rawValue)"
            }
        case .dns: return "the name is not found"
        case .tls: return "the certificate or the TLS handshake"
        default: return "error \((error as NSError).code)"
        }
    }

    /// VPN4TV: one GET down the chain, each step once, as Android's
    /// fetchSubscription: for our hosts first the mirror of the signed list that
    /// let us in within the last day (Mirrors), then `urlString` over
    /// URLSession, the bell mirror over URLSession, and, when neither has
    /// answered, the anchor (bell's address with the SNI pinned) and, with
    /// `search`, every other mirror of the list, all at once. A network error
    /// or a non-2xx answer of the first request moves on to the mirror; an
    /// answer from the mirror is final, as the anchor is the same server, which
    /// only a network error sends it to. Returns the first 2xx answer, else the
    /// last answer that came. Throws only when nothing answered at all: a
    /// timeout if any step timed out, else the last error. `quick`: the first
    /// request, when the mirror backs it, is [quickAttempts] tries of
    /// [quickTimeout] (again only after a timeout).
    /// `note` hears once who failed and how, when the answer did not come straight from the link.
    public static func fetch(_ urlString: String, headers: [String: String] = [:], timeout: TimeInterval, quick: Bool = false, search: Bool = false,
                             note: (@Sendable (_ line: String, _ came: Bool) -> Void)? = nil) async throws -> Response
    {
        try await fetch(urlString, headers: headers, timeout: timeout, quick: quick, search: search, by: Ways(note: note))
    }

    static func fetch(_ urlString: String, headers: [String: String], timeout: TimeInterval, quick: Bool, search: Bool, by ways: Ways) async throws -> Response {
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }
        var answer: Response?
        // What a mirror of the list refused with: said at the end, when nobody else has answered, for it may be out of order itself.
        var refused: Response?
        var failure: Error = URLError(.cannotConnectToHost)
        var timedOut = false
        var reasons: [String] = []

        func finish(_ response: Response, _ from: String) -> Response {
            if !reasons.isEmpty {
                ways.note?(reasons.joined(separator: "; ") + (response.isSuccess ? "; \(from) answered HTTP \(response.status)" : ""), response.isSuccess)
            }
            return response
        }
        func attempt(_ from: String, _ limit: TimeInterval, _ step: (TimeInterval) async throws -> Response) async throws -> Response? {
            do {
                let response = try await step(limit)
                if !response.isSuccess { reasons.append("\(from) answered HTTP \(response.status)") }
                return response
            } catch {
                if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                    throw CancellationError()
                }
                if (error as? URLError)?.code == .timedOut { timedOut = true }
                failure = error
                reasons.append("\(from) failed: \(reason(error, limit))")
                return nil
            }
        }

        let rest = rest(of: urlString)
        let door = rest == nil ? nil : ways.mirrors.last
        if let rest, let door {
            let (good, no, said) = try await through(door, rest, headers: headers, timeout: min(timeout, doorTimeout), by: ways)
            reasons += said
            if let good {
                ways.mirrors.worked(good.url)
                return finish(good, "the mirror \(door.host)")
            }
            refused = no
        }

        let mirrored = url.host.map { hosts.contains($0) } == true && mirror(urlString) != urlString
        let firstTries = quick && mirrored ? quickAttempts : 1
        for tryNumber in 1 ... firstTries {
            let response = try await attempt(shown(urlString), firstTries > 1 ? quickTimeout : timeout) { try await ways.session(urlString, headers, $0) }
            if let response {
                if response.isSuccess {
                    ways.mirrors.worked(urlString)
                    return finish(response.from(urlString), shown(urlString))
                }
                answer = response
                break
            }
            if (failure as? URLError)?.code != .timedOut || tryNumber == firstTries { break }
            try await Task.sleep(nanoseconds: ways.pause)
        }
        if let host = url.host, hosts.contains(host) {
            let target = mirror(urlString)
            var mirrorAnswered = false
            if target != urlString,
               let response = try await attempt(shown(target), search ? min(timeout, doorTimeout) : timeout, { try await ways.session(target, headers, $0) })
            {
                if response.isSuccess {
                    ways.mirrors.worked(target)
                    return finish(response.from(target), shown(target))
                }
                answer = response
                mirrorAnswered = true
            }
            if !mirrorAnswered {
                if search, answer == nil, let rest {
                    // Neither of the two: the mirror by its address and every other door, all at once.
                    let (good, no, said) = try await everyDoor(target, rest, except: door, headers: headers, timeout: timeout, by: ways)
                    reasons += said
                    if let good {
                        ways.mirrors.worked(good.url)
                        return finish(good, good.url == target ? "the mirror's address" : "the mirror \(URL(string: good.url)?.host ?? "")")
                    }
                    refused = refused ?? no
                } else if let response = try await attempt("the mirror's address", timeout, { try await ways.address(target, ip, headers, $0) }) {
                    if response.isSuccess { return finish(response.from(target), "the mirror's address") }
                    answer = response
                }
            }
        }
        if let answer = answer ?? refused { return finish(answer, "") }
        ways.note?(reasons.joined(separator: "; "), false)
        throw timedOut ? URLError(.timedOut) : failure
    }

    /// What a try at a door gave: a good answer, or the server's refusal there, and what was wrong with the ways that failed.
    private typealias Through = (good: Response?, refused: Response?, reasons: [String])

    /// One mirror of the signed list: by its name, then by the address the list gives for it.
    private static func through(_ mirror: MirrorList.Mirror, _ rest: String, headers: [String: String], timeout: TimeInterval, by ways: Ways) async throws -> Through {
        let link = mirror.base + rest
        var refused: Response?
        var reasons: [String] = []
        for address in [nil] + mirror.addresses.prefix(1).map(Optional.some) {
            let from = "the mirror \(mirror.host)" + (address == nil ? "" : " by its address")
            do {
                let response = if let address {
                    try await ways.address(link, address, headers, timeout)
                } else {
                    try await ways.session(link, headers, timeout)
                }
                if response.isSuccess { return (response.from(link), nil, reasons) }
                reasons.append("\(from) answered HTTP \(response.status)")
                if (400 ..< 500).contains(response.status) { refused = refused ?? response }
            } catch {
                if Task.isCancelled { throw CancellationError() }
                reasons.append("\(from) failed: \(reason(error, timeout))")
            }
        }
        return (nil, refused, reasons)
    }

    private static func everyDoor(_ target: String, _ rest: String, except door: MirrorList.Mirror?, headers: [String: String], timeout: TimeInterval, by ways: Ways) async throws -> Through {
        let found = await withTaskGroup(of: Through?.self) { group -> Through in
            group.addTask {
                do {
                    let response = try await ways.address(target, ip, headers, timeout)
                    return response.isSuccess ? (response.from(target), nil, []) : (nil, response, ["the mirror's address answered HTTP \(response.status)"])
                } catch {
                    return (nil, nil, ["the mirror's address failed: \(reason(error, timeout))"])
                }
            }
            group.addTask {
                // The list asked for anew first; then the doors, each on its own.
                await ways.mirrors.refresh()
                let doors = (ways.mirrors.list?.mirrors ?? []).filter { $0.base != door?.base }
                return await withTaskGroup(of: Through.self) { group -> Through in
                    for mirror in doors {
                        group.addTask { await (try? through(mirror, rest, headers: headers, timeout: min(timeout, doorTimeout), by: ways)) ?? (nil, nil, []) }
                    }
                    return await firstGood(&group)
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(doorsTotal * Double(NSEC_PER_SEC)))
                return nil
            }
            var refused: Response?
            var reasons: [String] = []
            var open = 2
            for await result in group {
                // Nil: the time is over.
                guard let result else { break }
                reasons += result.reasons
                if result.good != nil {
                    group.cancelAll()
                    return (result.good, nil, reasons)
                }
                refused = refused ?? result.refused
                open -= 1
                if open == 0 { break }
            }
            group.cancelAll()
            return (nil, refused, reasons)
        }
        if Task.isCancelled { throw CancellationError() }
        return found
    }

    private static func firstGood(_ group: inout TaskGroup<Through>) async -> Through {
        var refused: Response?
        var reasons: [String] = []
        for await result in group {
            reasons += result.reasons
            if result.good != nil {
                group.cancelAll()
                return (result.good, nil, reasons)
            }
            refused = refused ?? result.refused
        }
        return (nil, refused, reasons)
    }

    /// VPN4TV: one GET of `urlString` over URLSession and nothing after it: what
    /// the tunnel's extension makes for the app past the tunnel (PastTunnel).
    static func plainGet(_ urlString: String, headers: [String: String], timeout: TimeInterval) async throws -> Response {
        try await urlSessionGet(urlString, headers: headers, timeout: timeout)
    }

    private static func urlSessionGet(_ urlString: String, headers: [String: String], timeout: TimeInterval,
                                      session: URLSession = .shared) async throws -> Response
    {
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }
        // VPN4TV: never a cached answer: a subscription or a poll is always asked again.
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        var fields: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            guard let key = key as? String else { continue }
            fields[key.lowercased()] = (value as? String) ?? "\(value)"
        }
        return Response(status: http.statusCode, headers: fields, body: data)
    }

    /// HTTPS GET over a connection of its own, to `address` when given (an
    /// address known for the link's name, past DNS), else to the name. VPN4TV:
    /// HTTP/1.0, so the server sends no chunked body and frames it by closing;
    /// the status line and the headers are parsed from the raw answer.
    /// `connected` is called when the connection stands, TLS included.
    static func connectionGet(_ urlString: String, address: String? = nil, headers: [String: String], timeout: TimeInterval, connected: (@Sendable () -> Void)? = nil) async throws -> Response {
        guard let parts = URLComponents(string: urlString), parts.scheme == "https", let name = parts.host,
              let port = NWEndpoint.Port(rawValue: UInt16(exactly: parts.port ?? 443) ?? 0) else { throw URLError(.badURL) }
        let path = (parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath) + (parts.percentEncodedQuery.map { "?\($0)" } ?? "")

        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, name)
        let params = NWParameters(tls: tls)
        let conn = NWConnection(host: NWEndpoint.Host(address ?? name), port: port, using: params)
        // One serial queue for the connection's callbacks and the timers, so
        // `finished` and the received bytes are touched from one place only.
        let queue = DispatchQueue(label: "vpn4tv.infra-anchor")

        var reqStr = "GET \(path) HTTP/1.0\r\nHost: \(name)\(port == 443 ? "" : ":\(port)")\r\nConnection: close\r\n"
        for (k, v) in headers where k.lowercased() != "host" { reqStr += "\(k): \(v)\r\n" }
        reqStr += "\r\n"
        let request = Data(reqStr.utf8)

        let raw: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                var finished = false
                func finish(_ result: Result<Data, Error>) {
                    if finished { return }; finished = true
                    conn.cancel()
                    cont.resume(with: result)
                }
                queue.asyncAfter(deadline: .now() + timeout) {
                    finish(.failure(URLError(.timedOut)))
                }
                var body = Data()
                func receive() {
                    conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                        if let data { body.append(data) }
                        if let error { finish(.failure(error)); return }
                        if isComplete {
                            finish(.success(body))
                            return
                        }
                        receive()
                    }
                }
                conn.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        connected?()
                        conn.send(content: request, completion: .contentProcessed { error in
                            if let error { finish(.failure(error)); return }
                            receive()
                        })
                    case let .waiting(error):
                        // No route or refused: NWConnection would keep retrying
                        // until the deadline; give it a short grace instead.
                        queue.asyncAfter(deadline: .now() + waitingGrace) {
                            if conn.state != .ready { finish(.failure(error)) }
                        }
                    case let .failed(error):
                        finish(.failure(error))
                    case .cancelled:
                        finish(.failure(CancellationError()))
                    default:
                        break
                    }
                }
                conn.start(queue: queue)
            }
        } onCancel: {
            conn.cancel()
        }
        return try parseRawResponse(raw)
    }

    /// "HTTP/1.1 200 OK\r\nName: value\r\n…\r\n\r\nbody" → status, headers, body.
    private static func parseRawResponse(_ raw: Data) throws -> Response {
        guard let end = raw.range(of: Data("\r\n\r\n".utf8)) else { throw URLError(.badServerResponse) }
        let headBytes = raw.subdata(in: raw.startIndex ..< end.lowerBound)
        guard let head = String(data: headBytes, encoding: .utf8) ?? String(data: headBytes, encoding: .isoLatin1) else {
            throw URLError(.badServerResponse)
        }
        let lines = head.components(separatedBy: "\r\n")
        let statusParts = lines.first?.split(separator: " ") ?? []
        guard statusParts.count >= 2, statusParts[0].hasPrefix("HTTP/"), let status = Int(statusParts[1]) else {
            throw URLError(.badServerResponse)
        }
        var fields: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[line.startIndex ..< colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            fields[name] = value
        }
        return Response(status: status, headers: fields, body: raw.subdata(in: end.upperBound ..< raw.endIndex))
    }
}
