import Foundation

// VPN4TV: the head's side of an App Store purchase (contract agreed with the
// head, 2026-12-13, after Android's PlayKeys): POST /apple/purchase on
// api.vpn4tv.com, then on the bell.a4e.ar mirror, body
// {bundleId, productId, signedTransaction, appAccountToken}. The signed
// transaction is StoreKit's own (JWS); the head checks its chain itself and
// takes every value from it, the other fields only let it refuse early.
//   200 {key, expiresAt, state: active | grace | canceled, orderId}: the key's
//       link, a usual /configs/… one;
//   202 {state: pending}: kept for symmetry with Play, hardly ever here;
//   410 {reason: expired | revoked, expiresAt}: no right to the key now;
//   400 {reason}; 429, 503 and the rest: later.
// The same subscription (its renewals, a change of term) always gets the same
// key.
public enum StoreKeys {
    static let endpoint = "https://api.vpn4tv.com/apple/purchase"

    public enum Outcome: Equatable, Sendable {
        case key(Key)
        case pending
        case gone(reason: String, expiresAt: String?)
        case refused(reason: String)
        case retryLater(why: String)

        /// Whether the head has said its last word on this transaction: the
        /// transaction may be finished then, and is offered again otherwise.
        public var isFinal: Bool {
            switch self {
            case .key, .gone, .refused: true
            case .pending, .retryLater: false
            }
        }
    }

    public struct Key: Equatable, Sendable {
        public let url: String
        public let expiresAt: String?
        public let state: String
        public let orderId: String?

        public init(url: String, expiresAt: String?, state: String, orderId: String?) {
            self.url = url
            self.expiresAt = expiresAt
            self.state = state
            self.orderId = orderId
        }
    }

    /// One POST: the status and the body, or an error when nothing answered.
    public typealias Post = @Sendable (_ url: String, _ body: Data) async throws -> (status: Int, body: Data)

    /// The purchase to the head: api first, the mirror when api did not give a
    /// final answer; before them the mirror of the signed list that let us in
    /// within the last day, and after them the others of the list when nobody
    /// has answered at all. `post` is replaced in tests.
    public static func redeem(signedTransaction: String, productID: String, accountToken: String, bundleID: String,
                              mirrors: Mirrors = .shared, post: Post = StoreKeys.post) async -> Outcome
    {
        let body = requestBody(signedTransaction: signedTransaction, productID: productID, accountToken: accountToken, bundleID: bundleID)
        var last = "no answer"
        var answered = false
        func ask(_ urls: [String]) async -> Outcome? {
            for url in urls {
                do {
                    let answer = try await post(url, body)
                    answered = true
                    let outcome = outcomeOf(status: answer.status, body: answer.body)
                    if case let .retryLater(why) = outcome {
                        last = why
                        continue
                    }
                    mirrors.worked(url)
                    return outcome
                } catch {
                    if Task.isCancelled { return .retryLater(why: "cancelled") }
                    last = error.localizedDescription
                }
            }
            return nil
        }
        let rest = InfraAnchor.rest(of: endpoint) ?? ""
        let door = mirrors.last
        if let outcome = await ask([door.map { $0.base + rest }].compactMap { $0 } + [endpoint, InfraAnchor.mirror(endpoint)]) { return outcome }
        if !answered {
            await mirrors.refresh()
            if let outcome = await ask(mirrors.at(rest, except: door)) { return outcome }
        }
        return .retryLater(why: last)
    }

    static func requestBody(signedTransaction: String, productID: String, accountToken: String, bundleID: String) -> Data {
        let fields = [
            "bundleId": bundleID,
            "productId": productID,
            "signedTransaction": signedTransaction,
            "appAccountToken": accountToken,
        ]
        return (try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])) ?? Data()
    }

    static func outcomeOf(status: Int, body: Data) -> Outcome {
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        func text(_ name: String) -> String? {
            guard let value = json?[name] as? String, !value.isEmpty, value != "null" else { return nil }
            return value
        }
        switch status {
        case 200:
            guard let url = text("key") else { return .retryLater(why: "the answer has no key") }
            return .key(Key(url: url, expiresAt: text("expiresAt"), state: text("state") ?? "active", orderId: text("orderId")))
        case 202:
            return .pending
        case 410:
            return .gone(reason: text("reason") ?? "expired", expiresAt: text("expiresAt"))
        case 400:
            return .refused(reason: text("reason") ?? "bad request")
        default:
            return .retryLater(why: "HTTP \(status)" + (text("reason").map { ": \($0)" } ?? ""))
        }
    }

    /// The real POST, a minute to answer: a new buyer's key is set up on every
    /// server first. No cached answers.
    public static let post: Post = { url, body in
        guard let target = URL(string: url) else { throw URLError(.badURL) }
        var request = URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (http.statusCode, data)
    }

    // MARK: - what the head said, kept by key link

    /// What the head said about a purchase of this device: the order number
    /// for support (there is no Telegram account to find the buyer by) and the
    /// term, shown beside the key.
    public struct Bought: Codable, Equatable, Sendable {
        public var orderId: String?
        public var state: String
        public var expiresAt: String?
        public var productId: String

        public init(orderId: String?, state: String, expiresAt: String?, productId: String) {
            self.orderId = orderId
            self.state = state
            self.expiresAt = expiresAt
            self.productId = productId
        }
    }

    /// The kept answers as text (JSON, by key link) with one more written in.
    static func remembering(_ key: Key, productID: String, in kept: String) -> String {
        var all = decode(kept)
        all[key.url] = Bought(orderId: key.orderId, state: key.state, expiresAt: key.expiresAt, productId: productID)
        guard let data = try? JSONEncoder().encode(all), let text = String(data: data, encoding: .utf8) else { return kept }
        return text
    }

    static func bought(for keyURL: String?, in kept: String) -> Bought? {
        guard let keyURL, !keyURL.isEmpty else { return nil }
        return decode(kept)[keyURL]
    }

    private static func decode(_ kept: String) -> [String: Bought] {
        guard let data = kept.data(using: .utf8), !data.isEmpty else { return [:] }
        return (try? JSONDecoder().decode([String: Bought].self, from: data)) ?? [:]
    }

    public static func remember(_ key: Key, productID: String) async {
        let kept = await SharedPreferences.storePurchases.get()
        await SharedPreferences.storePurchases.set(remembering(key, productID: productID, in: kept))
    }

    /// Every kept answer, by key link (the key list reads them at once).
    public static func allBought() async -> [String: Bought] {
        decode(await SharedPreferences.storePurchases.get())
    }

    public static func boughtFor(_ keyURL: String?) async -> Bought? {
        bought(for: keyURL, in: await SharedPreferences.storePurchases.get())
    }

    /// Lines for Send to support (app.txt), as Android's key lines: the App
    /// Store country and each purchase's order number, product, state and
    /// term, by which support finds the buyer. No key links.
    static func reportLines(country: String, kept: String) -> [String] {
        var lines = ["store: country " + (country.isEmpty ? "unknown" : country)]
        let all = decode(kept)
        for url in all.keys.sorted() {
            guard let item = all[url] else { continue }
            lines.append("store purchase: order \(item.orderId ?? "none"), \(item.productId), \(item.state), until \(item.expiresAt ?? "unknown")")
        }
        return lines
    }

    public static func reportLines() async -> [String] {
        reportLines(country: await SharedPreferences.storeCountry.get(), kept: await SharedPreferences.storePurchases.get())
    }

    /// The latest of several keys the head gave (a restore sends every
    /// subscription of the account): by the end of the term, ISO 8601 text
    /// compares as text.
    public static func latest(_ keys: [Key]) -> Key? {
        keys.max { ($0.expiresAt ?? "") < ($1.expiresAt ?? "") }
    }

    /// Random per installation: StoreKit's appAccountToken, which the head
    /// keeps beside the purchase (Android: obfuscatedAccountId).
    public static func accountToken() async -> UUID {
        let kept = await SharedPreferences.storeAccountToken.get()
        if let uuid = UUID(uuidString: kept) { return uuid }
        let fresh = UUID()
        await SharedPreferences.storeAccountToken.set(fresh.uuidString)
        return fresh
    }
}
