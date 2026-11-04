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

    /// VPN4TV: what the screen shows, as Android's AddProfileScreen: waiting
    /// for the bot, adding what it sent, added (shown a moment before the
    /// screen closes), or failed with the reason (the polls go on: the bot can
    /// be asked again).
    public enum Phase: Equatable {
        case waiting
        case adding
        case done
        case failed(String)
    }

    /// The download's attempts while adding.
    @Published public var statusText: String = ""
    @Published public var userName: String = ""
    @Published public var phase: Phase = .waiting
    @Published public var showLanFallback = false

    public var isDone: Bool { phase == .done }

    private var netFailures = 0
    private var pollTask: Task<Void, Never>?
    /// VPN4TV: the import of what the bot sent runs on its own: closing the
    /// screen stops the polls, not the import of a key the server has already
    /// handed over (and taken off its queue).
    private var importTask: Task<Void, Never>?
    private weak var environments: ExtensionEnvironments?
    private var stoppedTunnelForPolls = false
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
    /// VPN4TV: where the button goes without the Telegram app.
    public var telegramWebURL: String { "https://t.me/VPN4TV_Bot?start=\(uuid)" }
    /// MTProto proxy fallback for when Telegram itself can't connect.
    public let telegramProxyURL = "tg://proxy?server=77.68.23.139&port=443&secret=eeda00e3c1b13bc091d0dde284f09a1dd27275747562652e7275"
    public let telegramProxyWebURL = "https://t.me/proxy?server=77.68.23.139&port=443&secret=eeda00e3c1b13bc091d0dde284f09a1dd27275747562652e7275"
    /// "D DDD DDD DDD" grouping for the on-screen code.
    public var codeDisplay: String {
        let c = Array(code10)
        guard c.count == 10 else { return code10 }
        return "\(c[0]) \(String(c[1...3])) \(String(c[4...6])) \(String(c[7...9]))"
    }

    // MARK: - lifecycle

    public func start(environments: ExtensionEnvironments) {
        guard pollTask == nil, !isDone else { return }
        self.environments = environments
        // VPN4TV: the tunnel is left as it is while the screen is open: opening
        // and closing it stopped the VPN and turned on-demand off before. It
        // stops when it holds up the polls, and before a key the bot sent is
        // downloaded (stopTunnel).
        pollTask = Task { await pollLoop() }
    }

    public func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// Fire an immediate extra poll (call on scenePhase == .active, i.e. after
    /// the user returns from the Telegram app).
    public func pokeOnResume() {
        guard !isDone, importTask == nil, pollTask != nil else { return }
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
            // VPN4TV: an import started: the next poll waits for it (a cancel
            // of this loop does not reach it).
            if let importTask {
                await importTask.value
            }
            if isDone || Task.isCancelled { break }
            // Count a network failure only when BOTH keys were unreachable.
            if failures == 2 {
                // VPN4TV: a running tunnel whose servers no longer answer holds
                // up the polls: it stops first, and the round does not count.
                if !stoppedTunnelForPolls, environments?.extensionProfile?.status.isConnected == true {
                    stoppedTunnelForPolls = true
                    await stopTunnel()
                    continue
                }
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
            // VPN4TV: the name is under "data", as Android reads it; at the top
            // level as the server sent it before.
            let info = json["data"] as? [String: Any] ?? json
            let first = info["first_name"] as? String ?? ""
            let last = info["last_name"] as? String ?? ""
            userName = [first, last].filter { !$0.isEmpty }.joined(separator: " ")
            return false
        case "vpn_config_processed":
            let configs = (json["config"] as? [Any])?.compactMap { $0 as? String } ?? []
            guard !configs.isEmpty, importTask == nil, !isDone else { return false }
            importTask = Task {
                await self.processConfigs(configs)
                self.importTask = nil
            }
            return true
        default:
            return false
        }
    }

    // MARK: - config processing

    private func processConfigs(_ configs: [String]) async {
        phase = .adding
        statusText = ""
        await stopTunnel()
        do {
            // VPN4TV: the import paste and LAN share (ManualImporter): parsing,
            // generation and the check run off the main actor, and the same
            // subscription again updates the profile that has it instead of
            // adding a copy. A few attempts, each shown, before giving up.
            let total = Self.fetchAttempts
            try await ManualImporter.importEntries(configs, fallbackName: userName, attempts: total) { attempt in
                await MainActor.run {
                    self.statusText = attempt == 1
                        ? String(localized: "Downloading the subscription…")
                        : String(format: String(localized: "Downloading the subscription… attempt %lld of %lld"), attempt, total)
                }
            }
            statusText = ""
            phase = .done
            stop()
            // VPN4TV: here and not in the view, which may be closed by now: the
            // new profile is the selected one, with saved start options for a
            // start by the system; its background updates are scheduled.
            if let environments {
                environments.profileUpdate.send()
                environments.selectedProfileUpdate.send()
                try? await environments.applySelectedProfile()
            }
            await ProfileUpdateTask.scheduleAfterImport()
        } catch {
            statusText = ""
            phase = .failed(error.localizedDescription)
        }
    }

    /// VPN4TV: a key arrived (or the polls get nowhere through the tunnel):
    /// a running tunnel stops first, as its servers may be the ones that no
    /// longer work and the key is already off the server. Until the system
    /// reports it down, a few seconds at most.
    private func stopTunnel() async {
        guard let profile = environments?.extensionProfile, profile.status.isConnected else { return }
        try? await profile.stop()
        let deadline = Date(timeIntervalSinceNow: 5)
        while profile.status != .disconnected, Date() < deadline {
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }
}
