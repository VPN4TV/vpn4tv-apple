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
        @Published public var downloadProgress: Double = 0
        @Published public var alert: AlertState?

        private var daily: Task<Void, Never>?

        public init() {}

        /// `present` is asked to bring the window to the front for the sheet.
        public func start(present: @escaping () async -> Void) {
            guard daily == nil else { return }
            daily = Task { [weak self] in
                while !Task.isCancelled {
                    if await SharedPreferences.checkUpdateEnabled.get(), await self?.findNew() == true {
                        await present()
                    }
                    try? await Task.sleep(nanoseconds: 24 * 3600 * NSEC_PER_SEC)
                }
            }
        }

        /// A version the person has not been shown yet.
        private func findNew() async -> Bool {
            guard let info = try? await check(tells: false) else { return false }
            return await SharedPreferences.lastShownUpdateVersion.get() != info.versionName
        }

        /// By hand from the settings; `tells`: a failure is shown.
        public func check(force: Bool = false, tells: Bool = true) async throws -> UpdateInfo? {
            guard !isChecking else { throw CancellationError() }
            isChecking = true
            defer { isChecking = false }
            do {
                updateInfo = try await MacUpdateFeed.check(force: force)
                return updateInfo
            } catch {
                logger.error("check for update failed: \(error.localizedDescription)")
                if tells { alert = AlertState(action: "check for update", error: error) }
                throw error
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

        public func downloadAndInstall(environments: ExtensionEnvironments) async {
            guard let updateInfo, !isDownloading else { return }
            isDownloading = true
            isInstalling = false
            downloadProgress = 0
            alert = nil
            do {
                let archive = try await MacUpdateInstaller.download(updateInfo) { progress in
                    Task { @MainActor [weak self] in self?.downloadProgress = progress }
                }
                isInstalling = true
                let app = try await Task.detached { try MacUpdateInstaller.unpack(archive, info: updateInfo) }.value
                // The new app replaces the system extension when it starts,
                // which would cut a running tunnel off without a word.
                if let profile = environments.extensionProfile, profile.status.isConnected {
                    try? await profile.stop()
                    for _ in 0 ..< 20 where profile.status != .disconnected {
                        try? await Task.sleep(nanoseconds: 250 * NSEC_PER_MSEC)
                    }
                }
                try MacUpdateInstaller.replace(with: app)
                try? MacUpdateInstaller.openWhenGone()
                exit(0)
            } catch {
                logger.error("update failed: \(error.localizedDescription)")
                isDownloading = false
                isInstalling = false
                alert = AlertState(action: "install update", error: error)
            }
        }
    }
#endif
