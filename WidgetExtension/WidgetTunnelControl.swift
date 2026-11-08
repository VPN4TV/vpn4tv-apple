import Foundation
import NetworkExtension

enum WidgetAppConfiguration {
    static let packageName: String = {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "BasePackageIdentifier") as? String else {
            fatalError("Missing BasePackageIdentifier in Info.plist")
        }
        return value
    }()

    static let appGroupID: String = {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String else {
            fatalError("Missing AppGroupIdentifier in Info.plist")
        }
        return value
    }()

    static var widgetControlKind: String {
        "\(packageName).widget.ServiceToggle"
    }

    /// The status widget (StatusWidget): the kind the app and the tunnel
    /// reload (Library's AppConfiguration.widgetStatusKind).
    static var widgetStatusKind: String {
        "\(packageName).widget.Status"
    }
}

/// VPN4TV: the app's links to its screens (Library's VPN4TVDeepLink): a tap
/// on a widget opens Home, or Add Key when there is no key; the small
/// widget's Connect before the VPN is allowed opens Home with the VPN
/// permission, and the app connects once it is given.
enum WidgetDeepLink {
    static let home = URL(string: "vpn4tv://home")!
    static let addKey = URL(string: "vpn4tv://add-key")!
    static let connect = URL(string: "vpn4tv://connect")!
}

/// VPN4TV: what the app keeps for the widgets and the control in the App
/// Group's defaults (Library's VPN4TVWidgetState writes them, under the same
/// keys): whether there is a key, the server the app last saw the tunnel use
/// for the selected key, and the Lock Screen privacy setting.
enum VPN4TVWidgetState {
    private enum Keys {
        static let hideStateWhenLocked = "vpn4tv.widget.hideStateWhenLocked"
        static let keyCount = "vpn4tv.widget.keyCount"
        static let keyID = "vpn4tv.widget.keyID"
        static let server = "vpn4tv.widget.server"
    }

    static let autoTag = "auto"

    private static var defaults: UserDefaults? {
        UserDefaults(suiteName: WidgetAppConfiguration.appGroupID)
    }

    /// Settings › App › «Скрывать VPN на заблокированном экране».
    static var hidesStateWhenLocked: Bool {
        defaults?.bool(forKey: Keys.hideStateWhenLocked) ?? false
    }

    /// False only once the app has seen that there is no key; before the
    /// app has run, as there is one.
    static var hasKey: Bool {
        guard let count = defaults?.object(forKey: Keys.keyCount) as? Int else {
            return true
        }
        return count > 0
    }

    /// The server recorded for the selected key, named as the app names it:
    /// «Авто — <server>» while connected, «Авто (лучший)» otherwise, or the
    /// server's whole name with its « · <id>» tail.
    static func serverLabel(connected: Bool) -> String? {
        guard let defaults,
              let record = defaults.dictionary(forKey: Keys.server),
              let selected = record["selected"] as? String, !selected.isEmpty
        else {
            return nil
        }
        let keyID = (defaults.object(forKey: Keys.keyID) as? NSNumber)?.int64Value
        guard (record["keyID"] as? NSNumber)?.int64Value == keyID else {
            return nil
        }
        guard selected == autoTag else {
            return selected
        }
        if connected, let pick = record["autoPick"] as? String, !pick.isEmpty {
            return String(format: String(localized: "Auto — %@"), pick)
        }
        return String(localized: "Auto (Best)")
    }
}

extension NEVPNStatus {
    var isStarted: Bool {
        switch self {
        case .connecting, .connected, .reasserting:
            return true
        default:
            return false
        }
    }
}

enum WidgetTunnelControl {
    static func currentIsStarted() async throws -> Bool {
        guard let manager = try await loadManager() else {
            return false
        }
        return manager.connection.status.isStarted
    }

    /// VPN4TV: the tunnel as the widgets show it.
    struct Snapshot: Sendable {
        /// The app has added its VPN configuration (the VPN is allowed).
        let configured: Bool
        let status: NEVPNStatus
        /// When it connected: the widgets' timer counts from it.
        let connectedDate: Date?

        var isTransitional: Bool {
            status == .connecting || status == .disconnecting
        }
    }

    /// VPN4TV: the system's status of the VPN configuration. The tunnel and
    /// the app ask for a reload while a start or a stop is still under way
    /// (the tunnel's own start returns before the system says connected): a
    /// step under way is waited for, up to `settle` seconds.
    static func snapshot(settle: TimeInterval = 0) async -> Snapshot {
        let deadline = Date().addingTimeInterval(settle)
        while true {
            guard let manager = try? await loadManager() else {
                return Snapshot(configured: false, status: .invalid, connectedDate: nil)
            }
            let snapshot = Snapshot(
                configured: true,
                status: manager.connection.status,
                connectedDate: manager.connection.connectedDate
            )
            if !snapshot.isTransitional || Date() >= deadline {
                return snapshot
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    static func setStarted(_ started: Bool) async throws {
        guard let manager = try await loadManager() else {
            NSLog("[WidgetTunnelControl] No tunnel configuration found")
            throw NSError(domain: "WidgetTunnelControl", code: 1, userInfo: [
                // VPN4TV: in the user's language, saying what to do: the app
                // opens on Home and asks for the VPN at the first Connect.
                NSLocalizedDescriptionKey: String(localized: "Open VPN4TV and press Connect to allow the VPN."),
            ])
        }

        if started {
            if manager.isEnabled == false {
                manager.isEnabled = true
            }
            if let proto = manager.protocolConfiguration as? NETunnelProviderProtocol,
               let config = proto.providerConfiguration,
               config["wasOnDemandEnabled"] as? Bool == true
            {
                var newConfig = config
                newConfig.removeValue(forKey: "wasOnDemandEnabled")
                proto.providerConfiguration = newConfig
                manager.isOnDemandEnabled = true
            }
            try await manager.saveToPreferences()
            do {
                try manager.connection.startVPNTunnel()
            } catch {
                NSLog("[WidgetTunnelControl] startVPNTunnel failed: \(error.localizedDescription)")
                throw error
            }
        } else {
            if manager.isOnDemandEnabled {
                if let proto = manager.protocolConfiguration as? NETunnelProviderProtocol {
                    var config = proto.providerConfiguration ?? [:]
                    config["wasOnDemandEnabled"] = true
                    proto.providerConfiguration = config
                }
                manager.isOnDemandEnabled = false
                try await manager.saveToPreferences()
            }
            manager.connection.stopVPNTunnel()
        }
    }

    private static func loadManager() async throws -> NETunnelProviderManager? {
        let managers = try await NETunnelProviderManager.loadAllFromPreferences()
        return managers.first
    }
}
