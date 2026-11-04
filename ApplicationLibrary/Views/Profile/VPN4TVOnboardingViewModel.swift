import Foundation
import Libbox
import Library
import SwiftUI

// VPN4TV: Swift port of the Android AddProfileScreen onboarding logic.
// Generates a uuid + a 10-digit code, shows a QR to the Telegram bot, and polls
// api.vpn4tv.com/poll for both keys until the bot pushes a config, which is run
// through ProxyParser + ConfigGenerator and saved as the active profile.
@MainActor
public final class VPN4TVOnboardingViewModel: ObservableObject {
    public let uuid = UUID().uuidString
    public let code10: String = (0 ..< 10).map { _ in String(Int.random(in: 0 ... 9)) }.joined()

    @Published public var statusText: String = ""
    @Published public var userName: String = ""
    @Published public var isDone = false
    @Published public var errorText: String?
    @Published public var showLanFallback = false

    private var netFailures = 0
    private var pollTask: Task<Void, Never>?
    /// VPN4TV: the server holds a poll 30 s (LONG_POLLING_TIMEOUT); the client
    /// waits longer, so an empty poll ends with the server's own answer
    /// instead of a client timeout a moment before it.
    private static let pollTimeout: TimeInterval = 45
    /// VPN4TV: the subscription download after the bot's answer: the message is
    /// taken off the server by then, so a failed download means asking the bot again.
    private static let fetchAttempts = 3

    public init() {}

    /// https link encoded in the QR (a phone camera scan opens the bot via the
    /// t.me universal link).
    public var telegramURL: String { "https://telegram.me/VPN4TV_Bot?start=\(uuid)" }
    /// tg:// deep link for the on-device "Open Telegram" button — opens the
    /// Telegram app directly instead of a browser (whose site may be blocked).
    public var telegramDeepLink: String { "tg://resolve?domain=VPN4TV_Bot&start=\(uuid)" }
    /// MTProto proxy fallback for when Telegram itself can't connect.
    public let telegramProxyURL = "tg://proxy?server=77.68.23.139&port=443&secret=eeda00e3c1b13bc091d0dde284f09a1dd27275747562652e7275"
    /// "D DDD DDD DDD" grouping for the on-screen code.
    public var codeDisplay: String {
        let c = Array(code10)
        guard c.count == 10 else { return code10 }
        return "\(c[0]) \(String(c[1...3])) \(String(c[4...6])) \(String(c[7...9]))"
    }

    // MARK: - lifecycle

    public func start(extensionProfile: ExtensionProfile?) {
        guard pollTask == nil else { return }
        // Tear down any active tunnel so /poll hits the underlying network
        // directly (a config routed through a now-removed server would hang).
        if let extensionProfile, extensionProfile.status.isConnected {
            Task { try? await extensionProfile.stop() }
        }
        pollTask = Task { await pollLoop() }
    }

    public func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// Fire an immediate extra poll (call on scenePhase == .active, i.e. after
    /// the user returns from the Telegram app).
    public func pokeOnResume() {
        guard !isDone, pollTask != nil else { return }
        Task { _ = await handle(await pollServer(uuid)) }
    }

    private func pollLoop() async {
        while !Task.isCancelled && !isDone {
            // VPN4TV: both keys at once, each answer handled as it comes: the
            // bot answers on either, and one long poll no longer holds up the other.
            var failures = 0
            await withTaskGroup(of: PollOutcome.self) { group in
                for id in [uuid, code10] {
                    group.addTask { await self.pollServer(id) }
                }
                for await outcome in group {
                    if case .networkError = outcome { failures += 1 }
                    if await handle(outcome) || isDone {
                        group.cancelAll()
                        break
                    }
                }
            }
            if isDone || Task.isCancelled { break }
            // Count a network failure only when BOTH keys were unreachable.
            if failures == 2 {
                netFailures += 1
                if netFailures >= 3 { showLanFallback = true }
            } else {
                netFailures = 0
            }
            try? await Task.sleep(nanoseconds: 5 * NSEC_PER_SEC)
        }
    }

    // MARK: - polling

    private enum PollOutcome {
        case data([String: Any])
        case empty          // server reached, nothing queued (type=timeout)
        case networkError   // endpoint threw
    }

    private func pollServer(_ id: String) async -> PollOutcome {
        // InfraAnchor: the address, then the bell mirror, then bell's IP with
        // the SNI pinned if DNS is blocked; each once.
        let headers = await HwidService.deviceHeaders()
        let response: InfraAnchor.Response
        do {
            response = try await InfraAnchor.fetch("https://api.vpn4tv.com/poll?uuid=\(id)", headers: headers, timeout: Self.pollTimeout)
        } catch let error as URLError where error.code == .timedOut {
            // VPN4TV: no answer within the hold counts as an empty poll, not
            // as an unreachable server.
            return .empty
        } catch {
            return .networkError
        }
        // A proxy that gave up holding the poll (bell's 30 s read timeout
        // against the server's 30 s hold) is an empty poll too.
        if response.status == 504 { return .empty }
        guard response.isSuccess else { return .networkError }
        guard let json = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] else { return .empty }
        if (json["type"] as? String) == "timeout" { return .empty }
        return .data(json)
    }

    /// Returns true when onboarding is complete (stop the loop).
    @discardableResult
    private func handle(_ outcome: PollOutcome) async -> Bool {
        guard case let .data(json) = outcome else { return false }
        switch json["type"] as? String {
        case "user_info":
            let first = json["first_name"] as? String ?? ""
            let last = json["last_name"] as? String ?? ""
            userName = [first, last].filter { !$0.isEmpty }.joined(separator: " ")
            if !userName.isEmpty { statusText = userName }
            return false
        case "vpn_config_processed":
            let configs = (json["config"] as? [Any])?.compactMap { $0 as? String } ?? []
            await processConfigs(configs)
            return isDone
        default:
            return false
        }
    }

    // MARK: - config processing

    private func processConfigs(_ configs: [String]) async {
        guard !configs.isEmpty else { return }
        do {
            var combined = ""
            var remoteURL = ""
            var fetchedTitle: String?
            var fetchedIntervalHours: Int?
            var fetchedUserInfo: SubscriptionUserInfo?
            var fetchedRuDirect: RuDirectHeaders?
            for entry in configs {
                let e = entry.trimmingCharacters(in: .whitespacesAndNewlines)
                if e.hasPrefix("http://") || e.hasPrefix("https://") {
                    remoteURL = e
                    // VPN4TV: a few attempts, each shown, before giving up.
                    let total = Self.fetchAttempts
                    let r = try await SubscriptionInfo.fetch(e, headers: await HwidService.deviceHeaders(), attempts: total) { attempt in
                        await MainActor.run {
                            self.statusText = attempt == 1
                                ? String(localized: "Downloading the subscription…")
                                : String(format: String(localized: "Downloading the subscription… attempt %lld of %lld"), attempt, total)
                        }
                    }
                    statusText = userName
                    combined += r.content + "\n"
                    fetchedTitle = fetchedTitle ?? r.title
                    fetchedIntervalHours = fetchedIntervalHours ?? r.updateIntervalHours
                    fetchedUserInfo = fetchedUserInfo ?? r.userInfo
                    fetchedRuDirect = fetchedRuDirect ?? r.ruDirect
                } else {
                    combined += e + "\n"
                }
            }

            let proxies = ProxyParser.parseSubscription(combined)
            guard !proxies.isEmpty else {
                errorText = String(localized: "No servers found in the subscription.")
                return
            }
            let generated = try ConfigGenerator.generateFull(proxies)

            // Validate the sing-box config before saving.
            var checkErr: NSError?
            LibboxCheckConfig(generated.singbox, &checkErr)
            if let checkErr { throw checkErr }

            let baseName = fetchedTitle ?? (userName.isEmpty ? (URL(string: remoteURL)?.host ?? "VPN4TV Subscription") : userName)
            let name = try await ProfileManager.uniqueName(baseName)
            let nextID = try await ProfileManager.nextID()
            let relPath = "configs/config_\(nextID).json"

            try await BlockingIO.run {
                let dir = FilePath.sharedDirectory.appendingPathComponent("configs", isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let absPath = FilePath.sharedDirectory.appendingPathComponent(relPath).path
                try ConfigGenerator.writeAll(configPath: absPath, generated)
            }

            let profile = Profile(
                name: name,
                type: remoteURL.isEmpty ? .local : .remote,
                path: relPath,
                remoteURL: remoteURL.isEmpty ? nil : remoteURL,
                autoUpdate: !remoteURL.isEmpty,
                autoUpdateInterval: Int32(max(60, (fetchedIntervalHours ?? 0) * 60)),
                lastUpdated: Date()
            )
            try await ProfileManager.create(profile)
            if let id = profile.id {
                await SubscriptionInfo.persist(fetchedUserInfo, profileID: id)
                await SubscriptionInfo.persistRuDirect(fetchedRuDirect, profileID: id)
                await SharedPreferences.selectedProfileID.set(id)
            }
            isDone = true
            stop()
        } catch {
            statusText = userName
            errorText = error.localizedDescription
        }
    }
}
