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

    /// api.vpn4tv.com → bell.a4e.ar mirror (bell proxies the same paths).
    public static func mirror(_ url: String) -> String {
        url.replacingOccurrences(of: "//api.vpn4tv.com/", with: "//bell.a4e.ar/")
    }

    /// GET with fallback: normal URLSession → (if the host is ours) the infra
    /// anchor (bell IP, SNI-pinned). Returns body bytes or nil.
    /// VPN4TV: `direct: false` for a caller whose own plain request has just
    /// failed: straight to the anchor, not another wait of `timeout` first.
    public static func get(_ urlString: String, headers: [String: String] = [:], timeout: TimeInterval = 30, direct: Bool = true) async -> Data? {
        if direct, let data = try? await urlSessionGet(urlString, headers: headers, timeout: timeout) { return data }
        guard let host = URL(string: urlString)?.host, hosts.contains(host) else { return nil }
        let target = mirror(urlString)
        return try? await anchoredGet(target, headers: headers, timeout: timeout)
    }

    private static func urlSessionGet(_ urlString: String, headers: [String: String], timeout: TimeInterval) async throws -> Data {
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }
        var req = URLRequest(url: url); req.timeoutInterval = timeout
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200 ..< 500).contains(http.statusCode) else { throw URLError(.badServerResponse) }
        return data
    }

    /// HTTPS/1.1 GET over NWConnection to `ip` with SNI = `sni`. Requests
    /// Connection: close so the server frames the body by closing (avoids
    /// chunked/content-length parsing). Returns the response body.
    private static func anchoredGet(_ urlString: String, headers: [String: String], timeout: TimeInterval) async throws -> Data {
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }
        let path = url.path.isEmpty ? "/" : url.path + (url.query.map { "?\($0)" } ?? "")

        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, sni)
        let params = NWParameters(tls: tls)
        let conn = NWConnection(host: NWEndpoint.Host(ip), port: 443, using: params)

        var reqStr = "GET \(path) HTTP/1.1\r\nHost: \(sni)\r\nConnection: close\r\n"
        for (k, v) in headers where k.lowercased() != "host" { reqStr += "\(k): \(v)\r\n" }
        reqStr += "\r\n"

        return try await withCheckedThrowingContinuation { cont in
            var finished = false
            func finish(_ result: Result<Data, Error>) {
                if finished { return }; finished = true
                conn.cancel()
                cont.resume(with: result)
            }
            let deadline = DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                finish(.failure(URLError(.timedOut)))
            }
            _ = deadline
            var body = Data()
            func receive() {
                conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                    if let data { body.append(data) }
                    if let error { finish(.failure(error)); return }
                    if isComplete {
                        // Strip HTTP headers (up to the first CRLFCRLF).
                        if let range = body.range(of: Data("\r\n\r\n".utf8)) {
                            finish(.success(body.subdata(in: range.upperBound ..< body.endIndex)))
                        } else {
                            finish(.success(body))
                        }
                        return
                    }
                    receive()
                }
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    conn.send(content: Data(reqStr.utf8), completion: .contentProcessed { error in
                        if let error { finish(.failure(error)); return }
                        receive()
                    })
                case let .failed(error):
                    finish(.failure(error))
                default:
                    break
                }
            }
            conn.start(queue: DispatchQueue.global())
        }
    }
}
