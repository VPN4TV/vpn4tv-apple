import Foundation
import Libbox
import Library
import SwiftUI
#if os(iOS)
    import UIKit
#endif

// VPN4TV: Swift port of the Android AddProfileScreen onboarding logic.
// Takes a uuid + a 10-digit code, shows a QR to the Telegram bot, and polls
// api.vpn4tv.com/poll for both keys until the bot pushes a config, which is run
// through ProxyParser + ConfigGenerator and saved as the active profile.
@MainActor
public final class VPN4TVOnboardingViewModel: ObservableObject {
    /// VPN4TV: the ids outlive the screen: the same ones for half an hour
    /// (PairingCode).
    private let ids = PairingCode.current()
    public var uuid: String { ids.uuid }
    public var code10: String { ids.digits }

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
    #if os(iOS)
        /// VPN4TV: the app is in the background (the user went to the bot in
        /// Telegram); see enterBackground.
        private var inBackground = false
        private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
        /// The loop waits here, between rounds, for the app to come back.
        private var foregroundWaiter: CheckedContinuation<Void, Never>?
        /// The loop asks, or is about to: it goes on under the background task.
        private var loopAtWork = false
        /// The background time ran out with the loop at work: it was stopped
        /// and starts again when the app is back.
        private var restartOnForeground = false
        /// The extra poll of a return to the app (pokeOnResume): out like a
        /// round, it keeps the background time and is cancelled with the rest.
        private var pokeTask: Task<Void, Never>?
        /// The import's own background time: it runs to its end (the new key
        /// selected, its start options saved) even when the app leaves the
        /// screen meanwhile.
        private var importBackgroundTask: UIBackgroundTaskIdentifier = .invalid
    #endif
    /// VPN4TV: which loop is the current one: the tail of a cancelled loop must
    /// not touch the state of the loop started after it.
    private var loopGeneration = 0
    /// VPN4TV: a key whose import failed and how often it came again: the server
    /// gives a key again for 3 minutes; a failed one is tried twice more, then
    /// only a different key from the bot is taken (no flicker of error and
    /// adding for 3 minutes).
    private var failedConfigs: [String]?
    private var failedRepeats = 0
    /// VPN4TV: the server holds an empty poll (8 s on 2026-12-31, 25 s before);
    /// the client waits longer, so it ends with the server's own answer
    /// instead of a client timeout a moment before it.
    private static let pollTimeout: TimeInterval = 45
    /// VPN4TV: how long the server held the last empty poll: what a round in
    /// the background needs.
    private var hold: TimeInterval = 8
    /// VPN4TV: the subscription download after the bot's answer: the message is
    /// taken off the server by then, so a failed download means asking the bot again.
    private static let fetchAttempts = 3
    /// VPN4TV: the keys that had come (KeyArrivals) when the screen was asked
    /// for: one more means that there is nothing left to do here.
    private let keysBefore: Int

    public init(keysBefore: Int? = nil) {
        self.keysBefore = keysBefore ?? KeyArrivals.shared.count
    }

    /// https link encoded in the QR (a phone camera scan opens the bot via the
    /// t.me universal link).
    public var telegramURL: String { "https://telegram.me/VPN4TV_Bot?start=\(botStart)" }
    /// tg:// deep link for the on-device "Open Telegram" button — opens the
    /// Telegram app directly instead of a browser (whose site may be blocked).
    public var telegramDeepLink: String { "tg://resolve?domain=VPN4TV_Bot&start=\(botStart)" }
    /// VPN4TV: where the button goes without the Telegram app.
    public var telegramWebURL: String { "https://t.me/VPN4TV_Bot?start=\(botStart)" }
    /// VPN4TV: this device buys the key in the App Store
    /// (StoreBilling.buysInStore), set by the screen: the bot is started with
    /// the mark as_ in front of the screen's id and the polls say src=as, so
    /// the bot answers by its App Store rules (Android: gp_ and src=gp). The
    /// polls themselves keep the plain id: the server strips the mark.
    @Published public var inStore = false
    private var botStart: String { StorePlans.botStart(uuid: uuid, inStore: inStore) }
    /// VPN4TV: our proxy for those whose Telegram does not open, while the server names one.
    @Published public private(set) var proxy: TelegramProxy?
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
        startLoop()
    }

    private func startLoop() {
        loopGeneration &+= 1
        let generation = loopGeneration
        pollTask = Task { await pollLoop(generation) }
    }

    /// VPN4TV: the key was bought in the App Store on this screen and is in
    /// the app already (StoreBilling added and selected it): the screen shows
    /// «Key added!» and closes as after a key from the bot.
    public func finishedByPurchase() {
        finish()
    }

    /// VPN4TV: a key came by another way while the screen stood open: a link
    /// from the bot's page, a key shared from another app, a purchase restored
    /// at launch. «Key added!» and the screen closes: left open it offered a
    /// subscription to somebody who has one. The bot's own key tells of itself
    /// (processConfigs).
    public func keysCame(_ count: Int) {
        guard count != keysBefore, phase != .adding else { return }
        finish()
    }

    private func finish() {
        guard !isDone else { return }
        // A key the bot may still send to these ids would only close the next
        // screen at once.
        PairingCode.used()
        statusText = ""
        phase = .done
        stop()
    }

    public func stop() {
        pollTask?.cancel()
        pollTask = nil
        #if os(iOS)
            // A loop waiting for the foreground ends with the cancel.
            foregroundWaiter?.resume()
            foregroundWaiter = nil
            restartOnForeground = false
            pokeTask?.cancel()
            endBackgroundTask()
        #endif
    }

    /// Fire an immediate extra poll (call on scenePhase == .active, i.e. after
    /// the user returns from the Telegram app).
    public func pokeOnResume() {
        guard !isDone, importTask == nil, pollTask != nil else { return }
        #if os(iOS)
            guard pokeTask == nil else { return }
            pokeTask = Task {
                _ = await handle(await pollServer(uuid))
                pokeTask = nil
                if inBackground { endBackgroundTaskIfIdle() }
            }
        #else
            Task { _ = await handle(await pollServer(uuid)) }
        #endif
    }

    private func pollLoop(_ generation: Int) async {
        while !Task.isCancelled && !isDone {
            #if os(iOS)
                // VPN4TV: in the background only while there is time for it
                // (enterBackground).
                await waitForForeground()
                if Task.isCancelled || isDone { break }
                loopAtWork = true
            #endif
            // On the screen, or on the way to the bot from it.
            ids.seen()
            // VPN4TV: both keys at once, each answer handled as it comes: the
            // bot answers on either, and one long poll no longer holds up the other.
            var failures = 0
            // As on Android: a second after an empty poll and after the user's
            // name (the key follows it), longer after anything else.
            var pause: UInt64 = 5
            await withTaskGroup(of: PollOutcome.self) { group in
                for id in [uuid, code10] {
                    group.addTask { await self.pollServer(id) }
                }
                for await outcome in group {
                    switch outcome {
                    case .networkError:
                        failures += 1
                    case let .nothing(_, held):
                        pause = 1
                        hold = held
                    case let .data(json):
                        if json["type"] as? String == "user_info" { pause = 1 }
                    case .empty:
                        break
                    }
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
            #if os(iOS)
                // In the background nothing is made of a failure: iOS may have
                // cut the round off itself.
                if inBackground {
                    try? await Task.sleep(nanoseconds: pause * NSEC_PER_SEC)
                    continue
                }
            #endif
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
            try? await Task.sleep(nanoseconds: pause * NSEC_PER_SEC)
        }
        #if os(iOS)
            if generation == loopGeneration {
                loopAtWork = false
                endBackgroundTaskIfIdle()
            }
        #endif
    }

    #if os(iOS)
        // MARK: - background (iOS)

        /// VPN4TV: the screen went to the background: the user is in Telegram,
        /// at the bot. iOS freezes an app a few seconds after it leaves the
        /// screen, and an answer that reaches a frozen app is lost — the bot's
        /// key went into a poll open from before, 8 tries out of 9 on
        /// 2026-11-08. The rounds go on here under a background task while its
        /// time (some 30 s) covers one more, so a key sent meanwhile is taken
        /// and added in the background; after that none starts until the app is
        /// back, so when the app does freeze, no poll of it is left open on the
        /// server to swallow the key.
        public func enterBackground() {
            guard !inBackground else { return }
            inBackground = true
            if loopAtWork || pokeTask != nil {
                beginBackgroundTask()
            }
        }

        /// The app is back: the waiting loop goes on at once; a loop the
        /// background time stopped starts again; otherwise one extra poll now —
        /// a round that was out when the app froze anyway may be dead, and a
        /// loop asleep between rounds would ask only seconds later.
        public func enterForeground() {
            guard inBackground else { return }
            inBackground = false
            endBackgroundTask()
            if let waiter = foregroundWaiter {
                foregroundWaiter = nil
                waiter.resume()
            } else if restartOnForeground {
                restartOnForeground = false
                if pollTask == nil, !isDone {
                    startLoop()
                }
            } else {
                pokeOnResume()
            }
        }

        private func waitForForeground() async {
            guard inBackground, !roundFitsBackground else { return }
            loopAtWork = false
            endBackgroundTaskIfIdle()
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                foregroundWaiter = continuation
            }
        }

        /// The background time that is left covers one more round, with a few
        /// seconds to spare.
        private var roundFitsBackground: Bool {
            backgroundTask != .invalid && UIApplication.shared.backgroundTimeRemaining > hold + 3
        }

        private func beginBackgroundTask() {
            guard backgroundTask == .invalid else { return }
            // Held strongly: UIKit drops the handler at endBackgroundTask, and a
            // task left running would get the app killed.
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "VPN4TV key") {
                self.backgroundTimeExpired()
            }
            // No time given: the polls out would freeze open on the server;
            // closed now, they leave the key to the next poll.
            if backgroundTask == .invalid {
                backgroundTimeExpired()
            }
        }

        private func endBackgroundTask() {
            guard backgroundTask != .invalid else { return }
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }

        /// Ends the polls' background time once neither the loop nor the extra
        /// poll is at work.
        private func endBackgroundTaskIfIdle() {
            if !loopAtWork, pokeTask == nil {
                endBackgroundTask()
            }
        }

        private func beginImportBackgroundTask() {
            guard importBackgroundTask == .invalid else { return }
            importBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "VPN4TV key import") {
                // Out of time: the import goes on when the app is back.
                self.endImportBackgroundTask()
            }
        }

        private func endImportBackgroundTask() {
            guard importBackgroundTask != .invalid else { return }
            UIApplication.shared.endBackgroundTask(importBackgroundTask)
            importBackgroundTask = .invalid
        }

        /// The time is up with polls still out: they would die with the frozen
        /// app and could take the key with them. Cancelled, they close their
        /// connections (the server sees that only over HTTP/2 to api.vpn4tv.com;
        /// otherwise its 3-minute copy of the key covers it); the loop starts
        /// again when the app is back. The import has a background time of its
        /// own.
        private func backgroundTimeExpired() {
            pokeTask?.cancel()
            // During an import the loop only waits for it.
            if !isDone, pollTask != nil, loopAtWork, importTask == nil {
                pollTask?.cancel()
                pollTask = nil
                loopAtWork = false
                restartOnForeground = true
            }
            endBackgroundTask()
        }
    #endif

    // MARK: - polling

    private enum PollOutcome {
        case data([String: Any])
        // our server's own word: nothing queued (type=timeout), the proxy it names, and how long it took to say so
        case nothing(TelegramProxy?, TimeInterval)
        case empty          // no answer to go by: a time limit, a page of the network's own
        case networkError   // endpoint threw
    }

    private func pollServer(_ id: String) async -> PollOutcome {
        // InfraAnchor: the address, then the bell mirror, then bell's IP with
        // the SNI pinned if DNS is blocked; each once.
        let headers = await HwidService.deviceHeaders()
        let asked = ProcessInfo.processInfo.systemUptime
        let response: InfraAnchor.Response
        do {
            // VPN4TV: redeliver=1: the server keeps a key it handed out for 3
            // minutes and gives it again to this id's next poll: an answer that
            // reached a frozen app was lost, and the key with it (2026-11-08).
            // Old Android clients do not send it: they add every key they get.
            let source = StorePlans.pollSource(inStore: inStore)
            response = try await InfraAnchor.fetch("https://api.vpn4tv.com/poll?uuid=\(id)&redeliver=1\(source)", headers: headers, timeout: Self.pollTimeout)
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
        if (json["type"] as? String) == "timeout" {
            return .nothing(TelegramProxy(answer: json, url: response.url), ProcessInfo.processInfo.systemUptime - asked)
        }
        return .data(json)
    }

    /// Returns true when onboarding is complete (stop the loop).
    @discardableResult
    private func handle(_ outcome: PollOutcome) async -> Bool {
        if case let .nothing(named, _) = outcome, proxy != named { proxy = named }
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
            if configs == failedConfigs {
                guard failedRepeats < 2 else { return false }
                failedRepeats += 1
            }
            #if os(iOS)
                beginImportBackgroundTask()
            #endif
            importTask = Task {
                await self.processConfigs(configs)
                self.importTask = nil
                #if os(iOS)
                    self.endImportBackgroundTask()
                #endif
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
                        ? String(localized: "Downloading the key…")
                        : String(format: String(localized: "Downloading the key… attempt %lld of %lld"), attempt, total)
                }
            }
            // The key is there: its ids end now, whether or not the screen is
            // still there to say so.
            PairingCode.used()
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
            if failedConfigs != configs {
                failedConfigs = configs
                failedRepeats = 0
            }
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
