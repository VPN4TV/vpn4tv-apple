import Foundation
import Library
import NetworkExtension
import UIKit

// VPN4TV: the Home Screen quick action (HIG, Home Screen quick actions: people
// expect at least one): Connect, or Disconnect while the VPN is on, the words
// of Home's button, without the app's name. The scene delegate hands a tap to
// QuickActionCenter, MainView runs it once the window can (after the data
// notice, with the VPN allowed).

enum QuickAction: String {
    case connect
    case disconnect
}

@MainActor
final class QuickActionCenter: ObservableObject {
    static let shared = QuickActionCenter()

    /// The action a tap asked for, until MainView takes it.
    @Published var pending: QuickAction?

    private var offered: QuickAction?

    /// The one item the icon's menu offers, by the tunnel's state.
    func offer(for status: NEVPNStatus) {
        let action: QuickAction = status.isStarted ? .disconnect : .connect
        guard action != offered else { return }
        offered = action
        UIApplication.shared.shortcutItems = [
            UIApplicationShortcutItem(
                type: action.rawValue,
                localizedTitle: action == .connect ? String(localized: "Connect") : String(localized: "Disconnect"),
                localizedSubtitle: nil,
                icon: UIApplicationShortcutIcon(systemImageName: "power"),
                userInfo: nil
            ),
        ]
    }

    /// No item while a remote device is in control: the action would act on
    /// this device's tunnel, which MainView does not touch then, and a tap
    /// would open the app to nothing (HIG, Home Screen quick actions: dynamic
    /// actions keep them relevant). offer() brings it back once the remote
    /// device is gone. Cleared even when this run has offered nothing yet:
    /// the system keeps the last run's item.
    func withdraw() {
        offered = nil
        UIApplication.shared.shortcutItems = []
    }

    @discardableResult
    func receive(_ item: UIApplicationShortcutItem) -> Bool {
        guard let action = QuickAction(rawValue: item.type) else {
            return false
        }
        pending = action
        return true
    }
}

/// SwiftUI creates it for every window and forwards the scene callbacks
/// (UIApplicationDelegateAdaptor › Scene delegates): a tap while the app runs,
/// and the one that launched it.
@MainActor
final class QuickActionSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_: UIScene, willConnectTo _: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        if let item = connectionOptions.shortcutItem {
            QuickActionCenter.shared.receive(item)
        }
    }

    func windowScene(_: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem, completionHandler: @escaping (Bool) -> Void) {
        completionHandler(QuickActionCenter.shared.receive(shortcutItem))
    }
}
