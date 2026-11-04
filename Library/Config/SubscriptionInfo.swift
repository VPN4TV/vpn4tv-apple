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
}

public enum SubscriptionInfo {

    /// Fetch a subscription with headers (URLSession). Captures profile-title,
    /// profile-update-interval, and subscription-userinfo — none of which the
    /// libbox HTTP client surfaces.
    public static func fetch(_ urlString: String, headers: [String: String]) async throws -> SubscriptionFetchResult {
        guard let url = URL(string: urlString) else {
            throw NSError(domain: "SubscriptionInfo", code: -1, userInfo: [NSLocalizedDescriptionKey: "bad url"])
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            let content = String(data: data, encoding: .utf8) ?? ""
            let http = response as? HTTPURLResponse
            func header(_ name: String) -> String? { http?.value(forHTTPHeaderField: name) }
            return SubscriptionFetchResult(
                content: content,
                title: decodeTitle(header("profile-title")),
                updateIntervalHours: header("profile-update-interval").flatMap { Int($0) },
                userInfo: parseUserInfo(header("subscription-userinfo")),
                ruDirect: http?.statusCode == 200 ? RuDirectHeaders(
                    off: header("x-vpn4tv-ru-direct")?.trimmingCharacters(in: .whitespaces) == "0",
                    extra: parseNameList(header("x-vpn4tv-ru-vpn"))
                ) : nil
            )
        } catch {
            // VPN4TV: DNS/URLSession blocked → fall back to the infra anchor
            // (SNI-pinned bell IP + api→bell mirror). Body only; the userinfo
            // headers are lost on this path, but recovering the config matters most.
            guard let data = await InfraAnchor.get(urlString, headers: headers, timeout: 30, direct: false) else {
                throw error
            }
            return SubscriptionFetchResult(
                content: String(data: data, encoding: .utf8) ?? "",
                title: nil, updateIntervalHours: nil, userInfo: nil
            )
        }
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
        return SubscriptionUserInfo(
            upload: pairs["upload"].flatMap { Int64($0) },
            download: pairs["download"].flatMap { Int64($0) },
            total: pairs["total"].flatMap { Int64($0) },
            expireEpochSec: pairs["expire"].flatMap { Int64($0) }
        )
    }

    /// profile-title header: plain UTF-8 or "base64:<base64(utf-8)>".
    public static func decodeTitle(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespaces), !trimmed.isEmpty else { return nil }
        guard trimmed.lowercased().hasPrefix("base64:") else { return trimmed }
        let payload = String(trimmed.dropFirst("base64:".count)).trimmingCharacters(in: .whitespaces)
        guard let data = B64.decode(payload), let s = String(data: data, encoding: .utf8) else { return nil }
        let t = s.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : t
    }

    // MARK: - persistence (App-Group, per profile)

    private static func pref(_ profileID: Int64) -> SharedPreferences.Preference<String> {
        SharedPreferences.Preference<String>("vpn4tv_userinfo_p\(profileID)", defaultValue: "")
    }

    public static func persist(_ info: SubscriptionUserInfo?, profileID: Int64) async {
        guard let info, let data = try? JSONEncoder().encode(info), let s = String(data: data, encoding: .utf8) else {
            await pref(profileID).set("")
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
