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
        /// The config or a bridge sidecar differs from what was stored, or
        /// what our server says about Russia direct does. Only then is anything
        /// written, and only then should a running tunnel reload.
        public let changed: Bool
    }

    /// VPN4TV: one update per profile at a time. Home's refresh on opening,
    /// the background task, the button and the refresh before a connect may
    /// overlap; a second caller waits for the update already running and gets
    /// its answer with `changed: false`, as the first caller applies the change.
    private actor InFlight {
        private var running: [Int64: Task<Result, Error>] = [:]

        func run(_ id: Int64, _ work: @escaping () async throws -> Result) async throws -> Result {
            if let task = running[id] {
                let result = try await task.value
                return Result(userInfo: result.userInfo, updateIntervalHours: result.updateIntervalHours, changed: false)
            }
            let task = Task { try await work() }
            running[id] = task
            defer { running[id] = nil }
            return try await task.value
        }
    }

    private static let inFlight = InFlight()

    /// Fetch `profile.remoteURL`, convert, and overwrite the profile's config +
    /// sidecars in place. Returns the parsed subscription user-info (also
    /// persisted). Throws if the profile has no remote URL, the fetch fails, the
    /// subscription has no servers, or the generated config is invalid.
    /// VPN4TV: `attempts` and `onAttempt` as in SubscriptionInfo.fetch, for
    /// onboarding bringing a subscription that is already there.
    @discardableResult
    public static func update(_ profile: Profile, attempts: Int = 1, onAttempt: ((Int) async -> Void)? = nil) async throws -> Result {
        guard let id = profile.id else { return try await perform(profile, attempts: attempts, onAttempt: onAttempt) }
        return try await inFlight.run(id) { try await perform(profile, attempts: attempts, onAttempt: onAttempt) }
    }

    private static func perform(_ profile: Profile, attempts: Int, onAttempt: ((Int) async -> Void)?) async throws -> Result {
        guard let remoteURL = profile.remoteURL, !remoteURL.isEmpty else {
            throw NSError(domain: "SubscriptionUpdater", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: String(localized: "This subscription has no link to update from.")])
        }

        let fetched = try await SubscriptionInfo.fetch(remoteURL, headers: await HwidService.deviceHeaders(), attempts: attempts, onAttempt: onAttempt)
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
        // A reload drops every connection, and the head asks for an update every
        // hour, most of which bring nothing new: report whether anything changed.
        let changed = try await BlockingIO.run {
            let oldConfig = try? String(contentsOfFile: absPath, encoding: .utf8)
            let old = ConfigGenerator.readSidecars(configPath: absPath)
            let changed = oldConfig != generated.singbox
                || old.xray != generated.xrayJSON || old.outline != generated.outlineJSON
                || old.wireproxy != generated.wireproxyJSON || old.olcrtc != generated.olcrtcJSON
                || old.tt != generated.ttJSON
            if changed {
                try ConfigGenerator.writeAll(configPath: absPath, generated)
            }
            return changed
        }

        // Russia direct as our server has it for this subscription: from a
        // successful answer only; a change reloads the running tunnel even when
        // the config stayed as it was. VPN4TV: an answer without
        // subscription-userinfo keeps the stored expiry (persist ignores nil).
        var routingChanged = false
        if let id = profile.id {
            await SubscriptionInfo.persist(fetched.userInfo, profileID: id)
            routingChanged = await SubscriptionInfo.persistRuDirect(fetched.ruDirect, profileID: id)
        }
        profile.lastUpdated = Date()
        if let hours = fetched.updateIntervalHours {
            profile.autoUpdateInterval = Int32(max(60, hours * 60))
        }
        try await ProfileManager.update(profile)

        return Result(userInfo: fetched.userInfo, updateIntervalHours: fetched.updateIntervalHours, changed: changed || routingChanged)
    }
}
