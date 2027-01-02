import Foundation

// VPN4TV: Swift port of the subscription header handling in
// com.vpn4tv.app.converter.HwidService (SubscriptionUserInfo, parseUserInfo,
// decodeTitleHeader, fetchSubscription). libbox's HTTP client does not expose
// response headers, so subscription fetches that need them use URLSession.
public struct SubscriptionUserInfo: Codable, Equatable {
    public let upload: Int64?
    public let download: Int64?
    public let total: Int64?
    public let expireEpochSec: Int64?

    public var isExpired: Bool {
        guard let e = expireEpochSec, e > 0 else { return false }
        return Double(e) * 1000 < Date().timeIntervalSince1970 * 1000
    }
}

/// VPN4TV: what our server says about Russia direct for a subscription.
/// `x-vpn4tv-ru-direct: 0` turns it off, `x-vpn4tv-ru-vpn: a.ru,b.su` names
/// more domains to keep on the VPN; no header means on, no extra names.
public struct RuDirectHeaders: Equatable {
    public let off: Bool
    public let extra: [String]
}

public struct SubscriptionFetchResult {
    public let content: String
    public let title: String?
    public let updateIntervalHours: Int?
    public let userInfo: SubscriptionUserInfo?
    /// Nil unless the answer was a 200 with its headers: nothing to go by,
    /// keep what is stored.
    public var ruDirect: RuDirectHeaders?
    /// `x-vpn4tv-gen` of a 200: the generation this key was made for (GenerationWatch).
    public var generation: Int64?
    /// Whether the answer was a 200 with its headers, so that a missing number means «none».
    public var hasHeaders = false
}

public enum SubscriptionInfo {
    /// VPN4TV: the wait for the bell mirror and the anchor in the chain
    /// (InfraAnchor.fetch); api.vpn4tv.com itself gets two quick tries first
    /// (InfraAnchor.quickTimeout), as Android 5.4.4 (54402).
    private static let requestTimeout: TimeInterval = 30

    /// Fetch a subscription with headers. Captures profile-title,
    /// profile-update-interval, and subscription-userinfo — none of which the
    /// libbox HTTP client surfaces. VPN4TV: down the chain of InfraAnchor.fetch
    /// (the address, the bell mirror, the anchor), with the headers on every
    /// path; a non-2xx answer is an error, not a subscription. `attempts` runs
    /// the chain again after a network error or a 5xx (2 s, then 4 s apart);
    /// `onAttempt` hears each attempt's number before it starts.
    /// While the tunnel is up the download rides it, as the app's other
    /// traffic does; when nothing answers that way (the server's own error is
    /// an answer), each server is asked once past the tunnel as well
    /// (PastTunnel), as Android's HwidService.fetchSubscription. With
    /// `pastTunnelFirst` the other way round: the download the key server
    /// itself called for (GenerationWatch), most likely because the servers of
    /// the key in use are gone, and the tunnel with them.
    ///
    /// A key page (KeyPage) gives its subscription with the page's own servers
    /// after it; `adding` as in `throughPage`.
    public static func fetch(_ urlString: String, headers: [String: String], attempts: Int = 1,
                             onAttempt: ((Int) async -> Void)? = nil,
                             pastTunnelFirst: Bool = false, adding: Bool = false) async throws -> SubscriptionFetchResult
    {
        guard let page = KeyPage.read(urlString) else {
            return try await fetchLink(urlString, headers: headers, attempts: attempts, onAttempt: onAttempt, pastTunnelFirst: pastTunnelFirst)
        }
        return try await throughPage(page, adding: adding) { link in
            try await fetchLink(link, headers: headers, attempts: attempts, onAttempt: onAttempt, pastTunnelFirst: pastTunnelFirst)
        }
    }

    /// The subscription of a key page with the page's own servers after its
    /// servers, both every time: the main server is only in the page. While the
    /// key is being added the page's servers do without a subscription that
    /// gives nothing, a later refresh brings the rest. At a refresh they do not:
    /// the servers of the subscription would go out of the key.
    static func throughPage(_ page: KeyPage, adding: Bool,
                            download: (String) async throws -> SubscriptionFetchResult) async throws -> SubscriptionFetchResult
    {
        let alone = SubscriptionFetchResult(content: page.links.joined(separator: "\n"), title: adding ? page.name : nil,
                                            updateIntervalHours: nil, userInfo: nil)
        guard let link = page.subscription else { return alone }
        let aloneWillDo = adding && !page.links.isEmpty
        let answer: SubscriptionFetchResult
        do {
            answer = try await download(link)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard aloneWillDo else { throw error }
            NSLog("VPN4TV: key page: its subscription did not answer, the servers of the page alone")
            return alone
        }
        let own = ProxyParser.parseSubscription(answer.content).count
        guard own > 0 else { return aloneWillDo ? alone : answer }
        let both = ([ProxyParser.plainList(answer.content).trimmingCharacters(in: .whitespacesAndNewlines)] + page.links).joined(separator: "\n")
        // A subscription may be a whole config instead of a list: with links after it one of the two is lost. It stays as it is.
        let whole = ProxyParser.parseSubscription(both).count == own + ProxyParser.parseSubscription(alone.content).count
        return SubscriptionFetchResult(
            content: whole ? both : answer.content, title: answer.title ?? alone.title, updateIntervalHours: answer.updateIntervalHours,
            userInfo: answer.userInfo, ruDirect: answer.ruDirect, generation: answer.generation, hasHeaders: answer.hasHeaders
        )
    }

    private static func fetchLink(_ urlString: String, headers: [String: String], attempts: Int,
                                  onAttempt: ((Int) async -> Void)?, pastTunnelFirst: Bool) async throws -> SubscriptionFetchResult
    {
        guard URL(string: urlString) != nil else {
            throw NSError(domain: "SubscriptionInfo", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "The key link is not valid.")])
        }
        var triedPastTunnel = false
        func pastTunnel() async -> SubscriptionFetchResult? {
            triedPastTunnel = true
            guard let response = await PastTunnel.fetchWithMirror(urlString, headers: headers, timeout: PastTunnel.keyWait) else { return nil }
            NSLog("VPN4TV: key: the download came past the tunnel")
            return result(from: response)
        }
        if pastTunnelFirst, let fetched = await pastTunnel() {
            return fetched
        }
        var lastError: Error = URLError(.cannotConnectToHost)
        for attempt in 1 ... max(1, attempts) {
            if attempt > 1 {
                try await Task.sleep(nanoseconds: UInt64(attempt - 1) * 2 * NSEC_PER_SEC)
            }
            await onAttempt?(attempt)
            let response: InfraAnchor.Response
            do {
                response = try await InfraAnchor.fetch(urlString, headers: headers, timeout: requestTimeout, quick: true, search: true) { line, came in
                    KeyNotes.write("key: " + line + (came ? "" : "; the key did not come this way"))
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                if !triedPastTunnel, let fetched = await pastTunnel() {
                    return fetched
                }
                continue
            }
            guard response.isSuccess else {
                lastError = NSError(domain: "SubscriptionInfo", code: response.status, userInfo: [
                    NSLocalizedDescriptionKey: String(format: String(localized: "The key server answered HTTP %lld."), response.status),
                ])
                // A 4xx says the same the next time.
                if response.status < 500 { break }
                continue
            }
            return result(from: response)
        }
        throw lastError
    }

    private static func result(from response: InfraAnchor.Response) -> SubscriptionFetchResult {
        func header(_ name: String) -> String? { response.header(name) }
        return SubscriptionFetchResult(
            content: String(data: response.body, encoding: .utf8) ?? "",
            title: decodeTitle(header("profile-title")),
            updateIntervalHours: header("profile-update-interval").flatMap { Int($0.trimmingCharacters(in: .whitespaces)) },
            userInfo: parseUserInfo(header("subscription-userinfo")),
            ruDirect: response.status == 200 ? RuDirectHeaders(
                off: header("x-vpn4tv-ru-direct")?.trimmingCharacters(in: .whitespaces) == "0",
                extra: parseNameList(header("x-vpn4tv-ru-vpn"))
            ) : nil,
            generation: response.status == 200 ? GenerationWatch.number(header("x-vpn4tv-gen")) : nil,
            hasHeaders: response.status == 200
        )
    }

    /// "upload=N; download=N; total=N; expire=epoch_sec" -> fields.
    public static func parseUserInfo(_ raw: String?) -> SubscriptionUserInfo? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespaces), !trimmed.isEmpty else { return nil }
        var pairs: [String: String] = [:]
        for part in trimmed.split(separator: ";") {
            guard let eq = part.firstIndex(of: "="), eq > part.startIndex else { continue }
            let key = part[part.startIndex..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            let val = part[part.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            pairs[key] = val
        }
        let info = SubscriptionUserInfo(
            upload: pairs["upload"].flatMap { Int64($0) },
            download: pairs["download"].flatMap { Int64($0) },
            total: pairs["total"].flatMap { Int64($0) },
            expireEpochSec: pairs["expire"].flatMap { Int64($0) }
        )
        // VPN4TV: a header with nothing readable in it is no info at all.
        if info.upload == nil, info.download == nil, info.total == nil, info.expireEpochSec == nil { return nil }
        return info
    }

    /// profile-title header: plain UTF-8 or "base64:<base64(utf-8)>".
    public static func decodeTitle(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespaces), !trimmed.isEmpty else { return nil }
        guard trimmed.lowercased().hasPrefix("base64:") else { return trimmed }
        let payload = String(trimmed.dropFirst("base64:".count)).trimmingCharacters(in: .whitespaces)
        guard let s = B64.decodeToString(payload) else { return nil }
        let t = s.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : t
    }

    // MARK: - persistence (App-Group, per profile)

    private static func pref(_ profileID: Int64) -> SharedPreferences.Preference<String> {
        SharedPreferences.Preference<String>("vpn4tv_userinfo_p\(profileID)", defaultValue: "")
    }

    /// VPN4TV: an answer without the header (a provider that dropped it, an
    /// error page) never erases what is kept: nil keeps the stored info.
    public static func persist(_ info: SubscriptionUserInfo?, profileID: Int64) async {
        guard let info, let data = try? JSONEncoder().encode(info), let s = String(data: data, encoding: .utf8) else {
            return
        }
        await pref(profileID).set(s)
    }

    public static func load(profileID: Int64) async -> SubscriptionUserInfo? {
        let s = await pref(profileID).get()
        guard !s.isEmpty, let data = s.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(SubscriptionUserInfo.self, from: data)
    }

    // MARK: - Russia direct (x-vpn4tv-ru-direct, x-vpn4tv-ru-vpn), per profile

    private static func ruDirectOffPref(_ profileID: Int64) -> SharedPreferences.Preference<Bool> {
        SharedPreferences.Preference<Bool>("vpn4tv_ru_direct_off_p\(profileID)", defaultValue: false)
    }

    private static func ruVpnExtraPref(_ profileID: Int64) -> SharedPreferences.Preference<String> {
        SharedPreferences.Preference<String>("vpn4tv_ru_vpn_p\(profileID)", defaultValue: "")
    }

    /// Keep what our server said about Russia direct for this profile. Returns
    /// whether it differs from what was kept (nothing kept = on, no extra
    /// names), so only a real change asks for a reload. Nil changes nothing.
    @discardableResult
    public static func persistRuDirect(_ headers: RuDirectHeaders?, profileID: Int64) async -> Bool {
        guard let headers else { return false }
        let extraText = headers.extra.joined(separator: ",")
        let keptOff = await ruDirectOffPref(profileID).get()
        let keptExtra = await ruVpnExtraPref(profileID).get()
        let changed = keptOff != headers.off || keptExtra != extraText
        if changed {
            await ruDirectOffPref(profileID).set(headers.off)
            await ruVpnExtraPref(profileID).set(extraText)
        }
        return changed
    }

    // MARK: - The key server's generation (x-vpn4tv-gen), per profile

    private static func generationPref(_ profileID: Int64) -> SharedPreferences.Preference<String> {
        SharedPreferences.Preference<String>("vpn4tv_generation_p\(profileID)", defaultValue: "")
    }

    /// Keep the generation the key's download carried; none (a key of another
    /// service, or our server with the signal off) forgets it, and the key takes
    /// no part in GenerationWatch.
    public static func persistGeneration(_ generation: Int64?, profileID: Int64) async {
        await generationPref(profileID).set(generation.map(String.init) ?? "")
    }

    public static func generation(profileID: Int64) async -> Int64? {
        GenerationWatch.number(await generationPref(profileID).get())
    }

    /// VPN4TV: a deleted profile takes what is kept for it along: a profile
    /// added later may get its id again and must not show its expiry or
    /// Russia direct state.
    public static func forget(profileID: Int64) async {
        try? await SharedPreferences.batchDelete([
            pref(profileID).name, ruDirectOffPref(profileID).name, ruVpnExtraPref(profileID).name,
            generationPref(profileID).name,
        ])
    }

    /// Our server turned Russia direct off for this profile.
    public static func ruDirectOff(profileID: Int64) async -> Bool {
        await ruDirectOffPref(profileID).get()
    }

    /// Names our server keeps on the VPN for this profile, besides the built-in exceptions.
    public static func ruVpnExtra(profileID: Int64) async -> [String] {
        await ruVpnExtraPref(profileID).get().split(separator: ",").map(String.init).filter { !$0.isEmpty }
    }

    /// `a.ru, b.su` → domain_suffix values: lower case, letters, digits, dots
    /// and dashes only, at most 500 of them. Anything else is dropped.
    static func parseNameList(_ raw: String?) -> [String] {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let pattern = "^\\.?[a-z0-9-]+(\\.[a-z0-9-]+)*$"
        var names: [String] = []
        for part in raw.split(separator: ",", omittingEmptySubsequences: false) {
            let name = part.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard (1 ... 253).contains(name.utf16.count),
                  name.range(of: pattern, options: .regularExpression) != nil,
                  !names.contains(name) else { continue }
            names.append(name)
            if names.count == 500 { break }
        }
        return names
    }
}
