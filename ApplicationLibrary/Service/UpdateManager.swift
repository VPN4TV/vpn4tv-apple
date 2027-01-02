#if os(macOS)
    import Foundation
    import Library
    import os
    import SwiftUI

    private let logger = Logger(category: "UpdateManager")

    /// VPN4TV: the updates of the variant from our site (the App Store updates
    /// the other one): looked for at launch and once a day, the sheet shown once
    /// for each new version.
    @MainActor
    public class UpdateManager: ObservableObject {
        @Published public var updateInfo: UpdateInfo?
        @Published public var isUpdateSheetPresented = false
        @Published public var isChecking = false
        @Published public var isDownloading = false
        @Published public var isInstalling = false
        @Published public var downloadedBytes: Int64 = 0
        /// Over the update's sheet: what went wrong with it.
        @Published public var alert: AlertState?
        /// Over the window: what a check by hand came to, when there is no sheet to show.
        @Published public var notice: AlertState?

        private var daily: Task<Void, Never>?
        private var installation: Task<Void, Never>?

        public init() {}

        /// `present` is asked to bring the window to the front for the sheet.
        public func start(present: @escaping () async -> Void) {
            guard daily == nil else { return }
            MacUpdateInstaller.removeLeftovers()
            daily = Task { [weak self] in
                // By the clock, looked at every hour: a wait does not run on
                // while the Mac sleeps, and a check without a network (at login)
                // is made again within the hour.
                var checked = Date.distantPast
                while !Task.isCancelled {
                    if abs(checked.timeIntervalSinceNow) >= 24 * 3600, await SharedPreferences.checkUpdateEnabled.get(),
                       let new = await self?.findNew()
                    {
                        checked = Date()
                        if new { await present() }
                    }
                    try? await Task.sleep(nanoseconds: 3600 * NSEC_PER_SEC)
                }
            }
        }

        /// Whether there is a version the person has not been shown yet; nil
        /// when the feed could not be read.
        private func findNew() async -> Bool? {
            do {
                guard let info = try await check() else { return false }
                return await SharedPreferences.lastShownUpdateVersion.get() != info.versionName
            } catch {
                return nil
            }
        }

        private func check() async throws -> UpdateInfo? {
            guard !isChecking else { throw CancellationError() }
            isChecking = true
            defer { isChecking = false }
            do {
                updateInfo = try await MacUpdateFeed.check(early: SharedPreferences.earlyVersions.get())
                return updateInfo
            } catch {
                logger.error("check for update failed: \(error.localizedDescription, privacy: .public)")
                throw error
            }
        }

        /// From the app's menu and from the settings: the answer is shown whatever it is.
        public func checkByHand() async {
            guard !isChecking, !isUpdateSheetPresented else { return }
            do {
                if try await check() != nil {
                    await showUpdateSheet()
                } else {
                    notice = AlertState(title: String(localized: "Check Update"), message: String(localized: "No updates available"))
                }
            } catch {
                notice = AlertState(action: "check for update", error: error)
            }
        }

        public func showUpdateSheet() async {
            guard let updateInfo else { return }
            await SharedPreferences.lastShownUpdateVersion.set(updateInfo.versionName)
            isUpdateSheetPresented = true
        }

        public func dismissUpdateSheet() {
            isUpdateSheetPresented = false
        }

        /// The download may be given up, the replacement may not.
        public func cancel() {
            guard !isInstalling else { return }
            installation?.cancel()
        }

        public func downloadAndInstall(environments: ExtensionEnvironments) {
            guard let updateInfo, !isDownloading else { return }
            isDownloading = true
            isInstalling = false
            downloadedBytes = 0
            alert = nil
            installation = Task {
                do {
                    try await install(updateInfo, environments: environments)
                } catch {
                    isDownloading = false
                    isInstalling = false
                    if Task.isCancelled { return }
                    logger.error("update failed: \(error.localizedDescription, privacy: .public)")
                    alert = AlertState(action: "install update", error: error)
                }
            }
        }

        private func install(_ info: UpdateInfo, environments: ExtensionEnvironments) async throws {
            let archive = try await MacUpdateInstaller.download(info) { bytes in
                Task { @MainActor [weak self] in self?.downloadedBytes = bytes }
            }
            defer { try? FileManager.default.removeItem(at: archive.deletingLastPathComponent()) }
            try Task.checkCancellation()
            isInstalling = true
            let app = try await Task.detached { try MacUpdateInstaller.unpack(archive, info: info) }.value
            // The new app replaces the system extension when it starts, which
            // would cut a running tunnel off without a word: it is stopped in
            // order, and the new app starts it again (MacApplication).
            let running = environments.extensionProfile.flatMap { $0.status.isConnected ? $0 : nil }
            let connected = running.map { $0.status != .disconnecting } ?? false
            if let running {
                try? await running.stop()
                for _ in 0 ..< 40 where running.status != .disconnected {
                    try? await Task.sleep(nanoseconds: 250 * NSEC_PER_MSEC)
                }
            }
            do {
                try MacUpdateInstaller.replace(with: app)
            } catch {
                if connected { try? await running?.start() }
                throw error
            }
            await SharedPreferences.connectAfterUpdate.set(connected)
            try? MacUpdateInstaller.openWhenGone()
            exit(0)
        }
    }
#endif
