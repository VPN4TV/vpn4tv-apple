import BackgroundTasks
import Foundation
import Library
#if canImport(UIKit)
    import UIKit
#endif

#if os(iOS) || os(tvOS)
    public class UIProfileUpdateTask: BGAppRefreshTask {
        private static let taskSchedulerPermittedIdentifier = AppConfiguration.backgroundTaskID

        private static var registered = false
        public static func configure() throws {
            if !registered {
                let success = BGTaskScheduler.shared.register(forTaskWithIdentifier: taskSchedulerPermittedIdentifier, using: nil) { task in
                    NSLog("profile update task started")
                    // VPN4TV: the expiration handler is in place before any work
                    // starts (it was set only after the work, so the system never
                    // got its answer in time), and the task completes exactly once.
                    let run = BackgroundRun(task)
                    task.expirationHandler = {
                        run.cancel()
                        try? scheduleUpdate(nil)
                        run.complete(success: false)
                    }
                    run.start {
                        await UIProfileUpdateTask.getAndUpdateProfiles()
                    }
                }
                if !success {
                    throw NSError(domain: "UIProfileUpdateTask", code: 0, userInfo: [NSLocalizedDescriptionKey: String(localized: "Register task failed")])
                }
                registered = true
            }
            schedule()
            Task {
                if await UIApplication.shared.backgroundRefreshStatus != .available {
                    await updateOnce()
                }
            }
        }

        /// VPN4TV: schedule the background update for the profiles there are
        /// now. Also after a remote profile is added outside the profile editor
        /// (onboarding, paste, LAN import): configure() at launch saw none, so
        /// nothing was scheduled until the next launch. Registering is left to
        /// configure(), which must run while the app launches.
        public static func schedule() {
            guard registered else { return }
            Task {
                BGTaskScheduler.shared.cancelAllTaskRequests()
                let profiles = try await ProfileManager.listAutoUpdateEnabled()
                if profiles.isEmpty {
                    return
                }
                try scheduleUpdate(ProfileUpdateTask.calculateEarliestBeginDate(profiles))
            }
        }

        private nonisolated static func updateOnce() async {
            NSLog("update profiles at start since background refresh unavailable")
            let profiles: [Profile]
            do {
                profiles = try await ProfileManager.listAutoUpdateEnabled()
            } catch {
                return
            }
            if profiles.isEmpty {
                return
            }
            _ = await ProfileUpdateTask.updateProfiles(profiles)
        }

        /// VPN4TV: returns the task's success; the caller completes it (also
        /// when there is nothing to update, which left the task open before).
        private nonisolated static func getAndUpdateProfiles() async -> Bool {
            let profiles: [Profile]
            do {
                profiles = try await ProfileManager.listAutoUpdateEnabled()
            } catch {
                return false
            }
            if profiles.isEmpty {
                return true
            }
            let success = await ProfileUpdateTask.updateProfiles(profiles)
            try? scheduleUpdate(ProfileUpdateTask.calculateEarliestBeginDate(profiles))
            return success
        }

        /// VPN4TV: one background run: its work, and setTaskCompleted called
        /// once, by the work or by the expiration handler, whichever is first.
        private final class BackgroundRun: @unchecked Sendable {
            private let task: BGTask
            private let lock = NSLock()
            private var work: Task<Void, Never>?
            private var completed = false

            init(_ task: BGTask) {
                self.task = task
            }

            func start(_ body: @escaping () async -> Bool) {
                let work = Task { [self] in
                    let success = await body()
                    complete(success: success)
                }
                lock.lock()
                self.work = work
                lock.unlock()
            }

            func cancel() {
                lock.lock()
                let work = work
                lock.unlock()
                work?.cancel()
            }

            func complete(success: Bool) {
                lock.lock()
                let first = !completed
                completed = true
                lock.unlock()
                if first {
                    task.setTaskCompleted(success: success)
                }
            }
        }

        private static func scheduleUpdate(_ earliestBeginDate: Date?) throws {
            let request = BGAppRefreshTaskRequest(identifier: taskSchedulerPermittedIdentifier)
            request.earliestBeginDate = earliestBeginDate
            try BGTaskScheduler.shared.submit(request)
        }
    }
#endif
