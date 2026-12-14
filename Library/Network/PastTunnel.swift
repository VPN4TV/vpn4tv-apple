import Foundation
import NetworkExtension

/// VPN4TV: a way past the tunnel for the app's own requests to the key
/// servers, as Android has by tying a socket to the network under the VPN
/// (HwidService.pastTheVpn) and the desktop client by an inbound of the core.
///
/// While the tunnel is up everything the app sends rides it, the download of a
/// key and the question about its generation included. A key whose servers are
/// all gone leaves a tunnel that carries nothing, and through it the key could
/// not get its new servers until the user turned the VPN off (Android report
/// BSVV84, 2026-12-02; the four servers taken out of every key on 2026-12-14).
/// The extension's own connections do not ride its tunnel, so the app hands
/// the request to the extension (an app message, as Send to support asks for
/// its lines) and the extension makes it: one GET, the answer back as it came.
/// Nothing new listens anywhere, and it works on every system the tunnel does.
public enum PastTunnel {
    /// The app's message starts with it. Not a property list, so never taken
    /// for reload options (ExtensionStartOptions): handleAppMessage looks for
    /// it first, as for SupportState.request.
    static let mark = Data("vpn4tv:past-tunnel\n".utf8)
    /// A key of sixty servers is some tens of kilobytes; an answer over this is not carried.
    static let maximumBody = 2 * 1024 * 1024
    /// The extension gives one request no longer than this, whatever the app asked.
    static let maximumWait: TimeInterval = 30
    /// What the app adds to the request's own wait for the message there and back.
    static let messageMargin: TimeInterval = 3
    /// The wait for a key's download past the tunnel, each server.
    public static let keyWait: TimeInterval = 15

    /// Set in the extension's process: nothing to go past from there.
    static var inExtension = false

    struct Request: Codable, Equatable {
        var url: String
        var headers: [String: String]
        var timeout: TimeInterval
    }

    struct Answer: Codable, Equatable {
        var status: Int
        var headers: [String: String]
        var body: Data
    }

    static func isRequest(_ message: Data) -> Bool {
        message.starts(with: mark)
    }

    static func encode(_ request: Request) -> Data {
        mark + ((try? JSONEncoder().encode(request)) ?? Data())
    }

    static func decodeRequest(_ message: Data) -> Request? {
        guard isRequest(message) else { return nil }
        return try? JSONDecoder().decode(Request.self, from: message.dropFirst(mark.count))
    }

    static func encode(_ answer: Answer) -> Data {
        (try? JSONEncoder().encode(answer)) ?? Data()
    }

    /// The extension's answer as the app's other requests give theirs; nil for
    /// no answer, an empty one (the request failed there) or one that is not ours.
    static func decodeAnswer(_ data: Data?) -> InfraAnchor.Response? {
        guard let data, !data.isEmpty, let answer = try? JSONDecoder().decode(Answer.self, from: data) else { return nil }
        var headers: [String: String] = [:]
        for (name, value) in answer.headers { headers[name.lowercased()] = value }
        return InfraAnchor.Response(status: answer.status, headers: headers, body: answer.body)
    }

    /// Extension: the request made from this process, which the tunnel does
    /// not carry. Empty for anything that is not an answer of the server: a
    /// message that does not read, a link that is not http(s), a failure on
    /// the way, a body over the limit.
    static func serve(
        _ message: Data,
        get: (String, [String: String], TimeInterval) async throws -> InfraAnchor.Response = InfraAnchor.plainGet
    ) async -> Data {
        guard let request = decodeRequest(message),
              let scheme = URL(string: request.url)?.scheme?.lowercased(), scheme == "https" || scheme == "http"
        else { return Data() }
        let timeout = min(max(request.timeout, 1), maximumWait)
        guard let response = try? await get(request.url, request.headers, timeout), response.body.count <= maximumBody else {
            return Data()
        }
        return encode(Answer(status: response.status, headers: response.headers, body: response.body))
    }

    /// App: one GET past the tunnel. Nil when there is no tunnel to go past
    /// (it is not connected: the app goes out by itself then), when the
    /// extension does not answer in time, or when the request failed there.
    public static func fetch(_ urlString: String, headers: [String: String] = [:], timeout: TimeInterval) async -> InfraAnchor.Response? {
        guard !inExtension, let tunnel = try? await ExtensionProfile.load() else { return nil }
        guard await MainActor.run(body: { tunnel.liveStatus }) == .connected else { return nil }
        let wait = min(max(timeout, 1), maximumWait)
        let message = encode(Request(url: urlString, headers: headers, timeout: wait))
        return decodeAnswer(await tunnel.pastTunnel(message, wait: wait + messageMargin))
    }

    /// App: `urlString` past the tunnel, then its mirror for our own server,
    /// each once, as Android asks each server past the VPN. The first answer
    /// with a 2xx status, else nil.
    public static func fetchWithMirror(_ urlString: String, headers: [String: String] = [:], timeout: TimeInterval,
                                       fetch: (String, [String: String], TimeInterval) async -> InfraAnchor.Response? = { await PastTunnel.fetch($0, headers: $1, timeout: $2) }) async -> InfraAnchor.Response?
    {
        var links = [urlString]
        let mirror = InfraAnchor.mirror(urlString)
        if mirror != urlString { links.append(mirror) }
        for link in links {
            if let response = await fetch(link, headers, timeout), response.isSuccess {
                return response
            }
        }
        return nil
    }
}
