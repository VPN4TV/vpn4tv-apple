import Foundation
import Libbox

// VPN4TV: re-fetch an existing remote subscription and regenerate its sing-box
// config through ProxyParser + ConfigGenerator (the same path onboarding uses).
// The upstream profile-update flow writes the fetched body verbatim, which is
// wrong for VPN4TV because the subscription returns proxy URIs / Xray-JSON /
// base64, not a sing-box config. Use this for manual + auto updates.
public enum SubscriptionUpdater {
    public struct Result {
        public let userInfo: SubscriptionUserInfo?
        public let updateIntervalHours: Int?
    }

    /// Fetch `profile.remoteURL`, convert, and overwrite the profile's config +
    /// sidecars in place. Returns the parsed subscription user-info (also
    /// persisted). Throws if the profile has no remote URL, the fetch fails, the
    /// subscription has no servers, or the generated config is invalid.
    @discardableResult
    public static func update(_ profile: Profile) async throws -> Result {
        guard let remoteURL = profile.remoteURL, !remoteURL.isEmpty else {
            throw NSError(domain: "SubscriptionUpdater", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "Profile has no subscription URL"])
        }

        let fetched = try await SubscriptionInfo.fetch(remoteURL, headers: await HwidService.deviceHeaders())
        let proxies = ProxyParser.parseSubscription(fetched.content)
        guard !proxies.isEmpty else {
            throw NSError(domain: "SubscriptionUpdater", code: -2,
                          userInfo: [NSLocalizedDescriptionKey: String(localized: "No servers found in the subscription.")])
        }
        let generated = try ConfigGenerator.generateFull(proxies)

        var checkErr: NSError?
        LibboxCheckConfig(generated.singbox, &checkErr)
        if let checkErr { throw checkErr }

        let absPath = FilePath.sharedDirectory.appendingPathComponent(profile.path).path
        try await BlockingIO.run {
            try ConfigGenerator.writeAll(configPath: absPath, generated)
        }

        if let id = profile.id {
            await SubscriptionInfo.persist(fetched.userInfo, profileID: id)
        }
        profile.lastUpdated = Date()
        if let hours = fetched.updateIntervalHours {
            profile.autoUpdateInterval = Int32(max(60, hours * 60))
        }
        try await ProfileManager.update(profile)

        return Result(userInfo: fetched.userInfo, updateIntervalHours: fetched.updateIntervalHours)
    }
}
