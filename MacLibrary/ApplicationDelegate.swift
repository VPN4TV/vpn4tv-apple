import AppKit
import ApplicationLibrary
import Foundation
import Libbox
import Library
import UserNotifications

open class ApplicationDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    public func applicationDidFinishLaunching(_: Notification) {
        LibboxPrepareCrashSignalHandlers()
        NativeCrashReporter.installForCurrentProcess()
        LibboxReinstallCrashSignalHandlers()
        NSLog("Here I stand")
        let options = LibboxSetupOptions()
        options.basePath = FilePath.sharedDirectory.relativePath
        options.workingPath = FilePath.workingDirectory.relativePath
        options.tempPath = FilePath.cacheDirectory.relativePath
        options.crashReportSource = "Application"
        var error: NSError?
        LibboxSetup(options, &error)
        if let error {
            NSLog("setup service error: \(error.localizedDescription)")
        }
        do {
            try ApplicationLocale.apply()
        } catch {
            NSLog("failed to set locale: \(error)")
        }
        let notificationCenter = UNUserNotificationCenter.current()
        // VPN4TV: the buttons in the user's language («Скопировать ссылку»,
        // «Открыть»; HIG, notifications › actions). Only the core's Tailscale
        // endpoint sends this category, which no VPN4TV key has; kept for
        // keys of one's own.
        notificationCenter.setNotificationCategories([
            UNNotificationCategory(
                identifier: "OPEN_URL",
                actions: [
                    UNNotificationAction(identifier: "COPY_URL", title: String(localized: "Copy URL"), options: .foreground, icon: UNNotificationActionIcon(systemImageName: "clipboard.fill")),
                    UNNotificationAction(identifier: "OPEN_URL", title: String(localized: "Open"), options: .foreground, icon: UNNotificationActionIcon(systemImageName: "safari.fill")),
                ],
                intentIdentifiers: []
            ),
        ])
        notificationCenter.delegate = self
        let event = NSAppleEventManager.shared().currentAppleEvent
        let launchedAsLogInItem =
            event?.eventID == kAEOpenApplication &&
            event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        // VPN4TV: always show the window on launch (the old background-only mode
        // is gone along with its toggle; the tray only affects window CLOSE).
        #if DEBUG
            if WindowSnapshot.isOn {
                WindowSnapshot.start()
                return
            }
        #endif
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        Task {
            do {
                try await ProfileUpdateTask.configure()
                if launchedAsLogInItem {
                    if await SharedPreferences.startedByUser.get() {
                        if let profile = try await ExtensionProfile.load() {
                            try await profile.start()
                        }
                    }
                }
            } catch {
                NSLog("application setup error: \(error.localizedDescription)")
            }
        }
    }

    public func userNotificationCenter(_: UNUserNotificationCenter, willPresent _: UNNotification) async -> UNNotificationPresentationOptions {
        .banner
    }

    public func userNotificationCenter(_: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        if let url = response.notification.request.content.userInfo["OPEN_URL"] as? String {
            switch response.actionIdentifier {
            case "COPY_URL":
                NSPasteboard.general.setString(url, forType: .URL)
            default:
                NSWorkspace.shared.open(URL(string: url)!)
            }
        }
    }

    /// VPN4TV: closing the window is not quitting, for quitting turns the VPN
    /// off. The app stays by the clock, or in the Dock without the icon there.
    public func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool {
        false
    }

    /// VPN4TV: the connection as Home has it (MacApplication).
    static var extensionProfile: (() -> ExtensionProfile?)?
    private static var leavesConnection = false

    /// Ends this copy of the app and leaves the VPN as it is: another copy takes over.
    static func handOver() {
        leavesConnection = true
        NSApp.terminate(nil)
    }

    /// VPN4TV: whoever quits is done with the VPN as well. The system would keep
    /// it on, with nothing left on the screen to tell. When the Mac restarts or
    /// the person signs out it is left as it is.
    public func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        guard !Self.leavesConnection, !QuitReason.isEndOfSession(NSAppleEventManager.shared().currentAppleEvent),
              let profile = Self.extensionProfile?(), profile.isPreparing || profile.liveStatus.isConnected
        else { return .terminateNow }
        for window in NSApp.windows { window.orderOut(nil) }
        Task {
            try? await profile.cancelStart()
            for _ in 0 ..< 50 where profile.liveStatus.isConnected { try? await Task.sleep(nanoseconds: 100 * NSEC_PER_MSEC) }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    public func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, NSApp.activationPolicy() == .accessory {
            NSApp.setActivationPolicy(.regular)
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.activate()
        }
        return true
    }
}
