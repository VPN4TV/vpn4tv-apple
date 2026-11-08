import Foundation
#if os(iOS)
    import WidgetKit
#endif

public extension Notification.Name {
    /// VPN4TV: the server the app saw the tunnel use changed
    /// (VPN4TVWidgetState.recordServer): the quick actions' subtitle follows.
    static let vpn4tvServerChanged = Notification.Name("vpn4tvServerChanged")
}

/// VPN4TV: what the iPhone's and the iPad's widgets, the Control Center control
/// and the Home Screen quick actions show besides the tunnel's own status,
/// which they read from the system (NETunnelProviderManager): whether there is
/// a key, the server the app last saw the tunnel use, and the Lock Screen
/// privacy setting (Settings › App). The widget extension links neither this
/// library nor its database, so they are kept in the App Group's defaults,
/// under the keys WidgetExtension/WidgetTunnelControl.swift reads
/// (VPN4TVWidgetState there). Not the key's name: Apple HomeView shows a
/// widget to the whole household (HIG, widgets › Apple HomeView). Written and
/// read on the iPhone and the iPad only: the other platforms have no widgets.
public enum VPN4TVWidgetState {
    private enum Keys {
        static let hideStateWhenLocked = "vpn4tv.widget.hideStateWhenLocked"
        static let keyCount = "vpn4tv.widget.keyCount"
        static let keyID = "vpn4tv.widget.keyID"
        static let server = "vpn4tv.widget.server"
    }

    /// The urltest group's tag, «Авто (лучший)» in the server list
    /// (ConfigGenerator: the "select" selector holds "auto" and the servers).
    public static let autoTag = "auto"

    #if os(iOS)
        private static var defaults: UserDefaults? {
            UserDefaults(suiteName: AppConfiguration.appGroupID)
        }
    #endif

    // MARK: - Lock Screen privacy

    /// Settings › App › «Скрывать VPN на заблокированном экране», off by
    /// default: on a locked device the control and the widgets do not show
    /// whether the VPN is on (privacySensitive). Switching from the Lock
    /// Screen stays as it is: an intent's authentication policy is fixed when
    /// the extension is built (its App Intents metadata), and a control cannot
    /// pick between two intents by a setting.
    public static var hidesStateWhenLocked: Bool {
        get {
            #if os(iOS)
                defaults?.bool(forKey: Keys.hideStateWhenLocked) ?? false
            #else
                false
            #endif
        }
        set {
            #if os(iOS)
                defaults?.set(newValue, forKey: Keys.hideStateWhenLocked)
                reloadControls()
                reloadWidgets()
            #endif
        }
    }

    // MARK: - Keys

    /// Home's list of keys as it read it (VPN4TVHomeView.reload): how many
    /// there are (none: the widgets ask for one) and the selected one's id,
    /// which the server below belongs to.
    public static func recordKeys(count: Int, selectedID: Int64?) {
        #if os(iOS)
            guard let defaults else { return }
            var changed = false
            if defaults.object(forKey: Keys.keyCount) as? Int != count {
                defaults.set(count, forKey: Keys.keyCount)
                changed = true
            }
            if storedKeyID(defaults) != selectedID {
                store(keyID: selectedID, defaults)
                changed = true
            }
            if changed {
                reloadWidgets()
            }
        #endif
    }

    /// Every change of the selected key, by whichever process makes it (the
    /// app, a shortcut that starts with another key): the server recorded
    /// for the key before is not shown for the new one
    /// (SharedPreferences.selectedProfileID).
    static func selectedKeyChanged(_ id: Int64?) {
        #if os(iOS)
            guard let defaults, storedKeyID(defaults) != id else { return }
            store(keyID: id, defaults)
            reloadWidgets()
        #endif
    }

    #if os(iOS)
        private static func storedKeyID(_ defaults: UserDefaults) -> Int64? {
            (defaults.object(forKey: Keys.keyID) as? NSNumber)?.int64Value
        }

        private static func store(keyID: Int64?, _ defaults: UserDefaults) {
            if let keyID {
                defaults.set(NSNumber(value: keyID), forKey: Keys.keyID)
            } else {
                defaults.removeObject(forKey: Keys.keyID)
            }
        }
    #endif

    // MARK: - Server

    /// The server the tunnel uses, as the app last saw it in the groups of the
    /// running core (ExtensionEnvironments): what the user selected, and for
    /// «Авто» the server it picked. The core keeps the selection for the next
    /// start (its cache file), so it is also the server a start will use.
    public struct Server: Equatable {
        /// The selector's choice: "auto" or a server's name, with its
        /// « · <id>» tail.
        public let selected: String
        /// The server «Авто» picked, when it had picked one.
        public let autoPick: String?

        public init(selected: String, autoPick: String?) {
            self.selected = selected
            self.autoPick = autoPick
        }

        /// As Home and the server list name it: «Авто — <server>» while
        /// connected, «Авто (лучший)» while it has no pick yet or the VPN is
        /// off (the pick may change at the next start), else the server's
        /// whole name.
        public func label(connected: Bool) -> String {
            guard selected == VPN4TVWidgetState.autoTag else {
                return selected
            }
            if connected, let autoPick, !autoPick.isEmpty {
                return String(format: String(localized: "Auto — %@"), autoPick)
            }
            return String(localized: "Auto (Best)")
        }
    }

    /// The server of the selected key, nil when none was recorded for it.
    public static func currentServer() -> Server? {
        #if os(iOS)
            guard let defaults,
                  let record = defaults.dictionary(forKey: Keys.server),
                  let selected = record["selected"] as? String, !selected.isEmpty
            else {
                return nil
            }
            let recordKeyID = (record["keyID"] as? NSNumber)?.int64Value
            guard recordKeyID == storedKeyID(defaults) else {
                return nil
            }
            let pick = record["autoPick"] as? String
            return Server(selected: selected, autoPick: pick?.isEmpty == false ? pick : nil)
        #else
            return nil
        #endif
    }

    /// The groups of the running core, as the app receives them: the
    /// selector Home switches servers with (the "select" selector, else the
    /// first selectable group, as VPN4TVHomeView.serverGroup) and, when it
    /// is on «Авто», the server the urltest group picked. Written only when
    /// it changed; the widgets and the quick actions follow.
    public static func recordServer(selected: String, autoPick: String?) {
        #if os(iOS)
            guard let defaults, !selected.isEmpty else { return }
            let keyID = storedKeyID(defaults)
            let pick = selected == autoTag ? (autoPick ?? "") : ""
            if let record = defaults.dictionary(forKey: Keys.server),
               record["selected"] as? String == selected,
               record["autoPick"] as? String == pick,
               (record["keyID"] as? NSNumber)?.int64Value == keyID
            {
                return
            }
            var record: [String: Any] = ["selected": selected, "autoPick": pick]
            if let keyID {
                record["keyID"] = NSNumber(value: keyID)
            }
            defaults.set(record, forKey: Keys.server)
            reloadWidgets()
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .vpn4tvServerChanged, object: nil)
            }
        #endif
    }

    // MARK: - Reloads

    /// The widgets read the state anew (the app on a change of the tunnel's
    /// status, the server or the keys; the tunnel when it starts or stops).
    public static func reloadWidgets() {
        #if os(iOS)
            WidgetCenter.shared.reloadTimelines(ofKind: AppConfiguration.widgetStatusKind)
        #endif
    }

    /// The Control Center control reads its value anew.
    public static func reloadControls() {
        #if os(iOS)
            if #available(iOS 18.0, *) {
                ControlCenter.shared.reloadControls(ofKind: AppConfiguration.widgetControlKind)
            }
        #endif
    }
}
