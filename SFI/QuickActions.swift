import Foundation
import Library
import NetworkExtension
import UIKit

// VPN4TV: the Home Screen quick actions (HIG, Home Screen quick actions: up to
// four, for high-value tasks, titled without the app's name): Connect, or
// Disconnect while the VPN is on, the words of Home's button, with the server
// as the subtitle; Servers while connected (the list comes from the running
// core, as Home's own server button); Add Key. The scene delegate hands a tap
// to QuickActionCenter, MainView runs it once the window can (after the data
// notice; before the VPN is allowed, Connect asks for it on Home). The
// widgets' links (vpn4tv://home, servers, add-key, connect: VPN4TVDeepLink)
// take the same way in. With several windows on the iPad an item names its target
// (targetContentIdentifier), which a window with Home takes and the log's own
// window never does (its scene handles no external events), so the system
// brings forward a window that runs it.

enum QuickAction: String {
    case connect
    case disconnect
    case servers
    case addKey = "add-key"
    /// Home, from a widget's link; no item of the icon's menu.
    case home
    /// The small widget's Connect before the VPN is allowed
    /// (vpn4tv://connect): Home with the VPN permission, then the connection;
    /// Home alone once the VPN is allowed, for any app can open the link. No
    /// item of the icon's menu.
    case allowVPN = "allow-vpn"

    init(_ link: VPN4TVDeepLink) {
        switch link {
        case .home: self = .home
        case .servers: self = .servers
        case .addKey: self = .addKey
        case .connect: self = .allowVPN
        }
    }
}

@MainActor
final class QuickActionCenter: ObservableObject {
    static let shared = QuickActionCenter()

    /// The action a tap asked for, until MainView takes it.
    @Published var pending: QuickAction?

    /// What the menu offers now: offered again only when it changes.
    private var offered: [String]?

    /// The items' target: the windows with Home, which take any.
    private static let target = "vpn4tv://quick-action"

    private static func item(_ action: QuickAction, title: String, subtitle: String?, symbol: String) -> UIApplicationShortcutItem {
        let item = UIMutableApplicationShortcutItem(
            type: action.rawValue,
            localizedTitle: title,
            localizedSubtitle: subtitle,
            icon: UIApplicationShortcutIcon(systemImageName: symbol),
            userInfo: nil
        )
        item.targetContentIdentifier = target
        return item
    }

    /// The icon's menu by the tunnel's state and the server it uses
    /// (VPN4TVWidgetState, as the app last saw it).
    func offer(for status: NEVPNStatus) {
        let connected = status.isConnectedStrict
        let toggle: QuickAction = status.isStarted ? .disconnect : .connect
        let server = VPN4TVWidgetState.currentServer()?.label(connected: connected)
        var items = [
            Self.item(
                toggle,
                title: toggle == .connect ? String(localized: "Connect") : String(localized: "Disconnect"),
                subtitle: server,
                symbol: "power"
            ),
        ]
        if connected {
            items.append(Self.item(.servers, title: String(localized: "Servers"), subtitle: nil, symbol: "server.rack"))
        }
        items.append(Self.item(.addKey, title: String(localized: "Add Key"), subtitle: nil, symbol: "plus"))
        let signature = items.map { "\($0.type)|\($0.localizedSubtitle ?? "")" }
        guard signature != offered else { return }
        offered = signature
        UIApplication.shared.shortcutItems = items
    }

    /// No item while a remote device is in control: the action would act on
    /// this device's tunnel, which MainView does not touch then, and a tap
    /// would open the app to nothing (HIG, Home Screen quick actions: dynamic
    /// actions keep them relevant). offer() brings them back once the remote
    /// device is gone. Cleared even when this run has offered nothing yet:
    /// the system keeps the last run's items.
    func withdraw() {
        offered = nil
        UIApplication.shared.shortcutItems = []
    }

    @discardableResult
    func receive(_ item: UIApplicationShortcutItem) -> Bool {
        // The links' own actions are no items of the menu.
        guard let action = QuickAction(rawValue: item.type), action != .home, action != .allowVPN else {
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
