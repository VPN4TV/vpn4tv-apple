import Foundation
import Libbox
import NetworkExtension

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
    /// `pastTunnelFirst`: as in SubscriptionInfo.fetch, for the refresh the key server called for.
    @discardableResult
    public static func update(_ profile: Profile, attempts: Int = 1, onAttempt: ((Int) async -> Void)? = nil,
                              pastTunnelFirst: Bool = false) async throws -> Result
    {
        guard let id = profile.id else {
            return try await perform(profile, attempts: attempts, onAttempt: onAttempt, pastTunnelFirst: pastTunnelFirst)
        }
        return try await inFlight.run(id) {
            try await perform(profile, attempts: attempts, onAttempt: onAttempt, pastTunnelFirst: pastTunnelFirst)
        }
    }

    /// The profile's tunnel is up or on its way up: it runs, or is about to be
    /// given, the stored files.
    private static func tunnelRuns(_ profile: Profile) async -> Bool {
        guard let id = profile.id, await SharedPreferences.selectedProfileID.get() == id else { return false }
        guard let tunnel = try? await ExtensionProfile.load() else { return false }
        switch await MainActor.run { tunnel.liveStatus } {
        case .connecting, .connected, .reasserting:
            return true
        default:
            return false
        }
    }

    private static func perform(_ profile: Profile, attempts: Int, onAttempt: ((Int) async -> Void)?,
                                pastTunnelFirst: Bool) async throws -> Result
    {
        guard let remoteURL = profile.remoteURL, !remoteURL.isEmpty else {
            throw NSError(domain: "SubscriptionUpdater", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: String(localized: "This key has no link to update from.")])
        }

        let fetched = try await SubscriptionInfo.fetch(remoteURL, headers: await HwidService.deviceHeaders(), attempts: attempts,
                                                       onAttempt: onAttempt, pastTunnelFirst: pastTunnelFirst)
        let parsed = ProxyParser.parseSubscription(fetched.content)
        guard !parsed.isEmpty else {
            throw NSError(domain: "SubscriptionUpdater", code: -2,
                          userInfo: [NSLocalizedDescriptionKey: String(localized: "No servers found in the key.")])
        }
        // VPN4TV: checked by the core, and without the server it refuses, if
        // there is one: it used to fail the whole refresh (OutboundSkip).
        let made = try OutboundSkip.generate(parsed)
        let generated = made.config
        let proxies = made.proxies

        let absPath = FilePath.sharedDirectory.appendingPathComponent(profile.path).path
        // A reload drops every connection, and the head asks for an update every
        // hour, most of which bring nothing new: report whether anything changed.
        // The same servers in another order (the head ranks the keys of long
        // subscriptions every few hours) are no change for a tunnel that runs:
        // the files stay as they are until a refresh finds the tunnel down or
        // brings a real change (ServersOrder).
        let servers = try ServersOrder.serversMark(proxies)
        let running = await tunnelRuns(profile)
        let stored = try await BlockingIO.run {
            try ServersOrder.store(generated, servers: servers, configPath: absPath, running: running)
        }
        if stored.reordered {
            NSLog("VPN4TV: key refresh: the same servers in another order, the running tunnel keeps its own")
        }
        let changed = stored.changed

        // Russia direct as our server has it for this subscription: from a
        // successful answer only; a change reloads the running tunnel even when
        // the config stayed as it was. VPN4TV: an answer without
        // subscription-userinfo keeps the stored expiry (persist ignores nil).
        var routingChanged = false
        if let id = profile.id {
            await SubscriptionInfo.persist(fetched.userInfo, profileID: id)
            routingChanged = await SubscriptionInfo.persistRuDirect(fetched.ruDirect, profileID: id)
            if fetched.hasHeaders {
                await SubscriptionInfo.persistGeneration(fetched.generation, profileID: id)
            }
            LeftOutServers.note(made.leftOut.map(\.tag), profileID: id)
        }
        profile.lastUpdated = Date()
        if let hours = fetched.updateIntervalHours {
            profile.autoUpdateInterval = Int32(max(60, hours * 60))
        }
        try await ProfileManager.update(profile)

        return Result(userInfo: fetched.userInfo, updateIntervalHours: fetched.updateIntervalHours, changed: changed || routingChanged)
    }
}
