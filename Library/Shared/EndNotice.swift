import Foundation
import NetworkExtension
#if !os(tvOS)
    import UserNotifications
#endif

/// VPN4TV: a connection that has ended though nobody disconnected: another VPN app took its place, the system gave it up, or
/// the extension was gone. Nothing on the screen said so, and the person went on without the VPN. The extension notes why in
/// the App Group's defaults and tells it quietly in the Notification Center; the app says it on Home until the next Connect.
/// The Mac's system extension has defaults of its own: there the app goes by what it sees itself (ExtensionProfile.endedByItself).
public enum EndNotice {
    public enum Why: String, Sendable {
        case otherVPN
        case system
    }

    private static let key = "vpn4tv.end"
    /// The start option: the connection is kept by the system (Always Connected, rules).
    static let optionOnDemand = "vpn4tvOnDemand"
    private static var store: UserDefaults { UserDefaults(suiteName: FilePath.groupName) ?? .standard }

    /// What the system says of a stop: nil when a person, or an update of the app, is behind it.
    static func why(_ reason: NEProviderStopReason) -> Why? {
        switch reason {
        case .superceded, .configurationDisabled: .otherVPN
        case .providerFailed, .noNetworkAvailable, .unrecoverableNetworkChange, .configurationFailed, .idleTimeout, .connectionFailed: .system
        default: reason.rawValue == 17 ? .system : nil // .internalError, iOS 16 and macOS 13
        }
    }

    /// Extension: a start; what was before is over.
    static func began() { store.removeObject(forKey: key) }

    /// Extension: a stop. With on-demand the system brings the connection back by itself: nothing to tell.
    static func ended(_ reason: NEProviderStopReason, onDemand: Bool) async {
        guard let why = why(reason), !onDemand else { return }
        store.set(why.rawValue, forKey: key)
        await tell(why)
    }

    /// The extension was gone without a stop (SessionMarker).
    static func vanished() { store.set(Why.system.rawValue, forKey: key) }

    /// App: why the connection ended by itself, if it did.
    public static func pending() -> Why? { store.string(forKey: key).flatMap(Why.init) }

    /// App: the person knows.
    public static func forget() { store.removeObject(forKey: key) }

    // MARK: - the notification

    public static var title: String { String(localized: "The VPN turned off") }

    public static func text(_ why: Why) -> String {
        switch why {
        case .otherVPN: String(localized: "Another VPN app was turned on.")
        case .system: String(localized: "The internet goes without it now.")
        }
    }

    /// App: after the first connect. Quiet (provisional): no question is asked, and the first notification itself offers to turn them off.
    public static func allow() {
        #if !os(tvOS)
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .provisional]) { _, _ in }
        #endif
    }

    public static func tell(_ why: Why) async {
        #if !os(tvOS)
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = text(why)
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: key, content: content, trigger: nil))
        #endif
    }
}
