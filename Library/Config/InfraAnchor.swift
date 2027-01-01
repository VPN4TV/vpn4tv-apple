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

    /// VPN4TV: one GET down the chain, each step once, as Android's
    /// fetchSubscription: `urlString` over URLSession; for our hosts then the
    /// bell mirror over URLSession, then the anchor (bell's address with the SNI
    /// pinned). A network error or a non-2xx answer of the first request moves
    /// on to the mirror; an answer from the mirror is final, as the anchor is
    /// the same server, which only a network error sends it to. Returns the
    /// first 2xx answer, else the last answer that came. Throws only when
    /// nothing answered at all: a timeout if any step timed out (for a long
    /// poll that means no answer within its hold, not no network), else the
    /// last error. `quick`: the first request, when the mirror backs it, is
    /// [quickAttempts] tries of [quickTimeout] (again only after a timeout),
    /// the mirror and the anchor keep `timeout`; not for a long poll.
    public static func fetch(_ urlString: String, headers: [String: String] = [:], timeout: TimeInterval, quick: Bool = false) async throws -> Response {
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }
        var answer: Response?
        var failure: Error = URLError(.cannotConnectToHost)
        var timedOut = false

        func attempt(_ step: () async throws -> Response) async throws -> Response? {
            do {
                return try await step()
            } catch {
                if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                    throw CancellationError()
                }
                if (error as? URLError)?.code == .timedOut { timedOut = true }
                failure = error
                return nil
            }
        }

        let mirrored = url.host.map { hosts.contains($0) } == true && mirror(urlString) != urlString
        let firstTries = quick && mirrored ? quickAttempts : 1
        for tryNumber in 1 ... firstTries {
            let response = try await attempt {
                if firstTries > 1 {
                    return try await urlSessionGet(urlString, headers: headers, timeout: quickTimeout, session: quickSession)
                }
                return try await urlSessionGet(urlString, headers: headers, timeout: timeout)
            }
            if let response {
                if response.isSuccess { return response.from(urlString) }
                answer = response
                break
            }
            if (failure as? URLError)?.code != .timedOut || tryNumber == firstTries { break }
            try await Task.sleep(nanoseconds: NSEC_PER_SEC)
        }
        if let host = url.host, hosts.contains(host) {
            let target = mirror(urlString)
            var mirrorAnswered = false
            if target != urlString,
               let response = try await attempt({ try await urlSessionGet(target, headers: headers, timeout: timeout) })
            {
                if response.isSuccess { return response.from(target) }
                answer = response
                mirrorAnswered = true
            }
            if !mirrorAnswered,
               let response = try await attempt({ try await anchoredGet(target, headers: headers, timeout: timeout) })
            {
                if response.isSuccess { return response.from(target) }
                answer = response
            }
        }
        if let answer { return answer }
        throw timedOut ? URLError(.timedOut) : failure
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

    /// HTTPS GET over NWConnection to `ip` with SNI = `sni`. VPN4TV: HTTP/1.0,
    /// so the server sends no chunked body and frames it by closing; the
    /// status line and the headers are parsed from the raw answer.
    private static func anchoredGet(_ urlString: String, headers: [String: String], timeout: TimeInterval) async throws -> Response {
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }
        let path = url.path.isEmpty ? "/" : url.path + (url.query.map { "?\($0)" } ?? "")

        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, sni)
        let params = NWParameters(tls: tls)
        let conn = NWConnection(host: NWEndpoint.Host(ip), port: 443, using: params)
        // One serial queue for the connection's callbacks and the timers, so
        // `finished` and the received bytes are touched from one place only.
        let queue = DispatchQueue(label: "vpn4tv.infra-anchor")

        var reqStr = "GET \(path) HTTP/1.0\r\nHost: \(sni)\r\nConnection: close\r\n"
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
