import SwiftUI

/// VPN4TV: a light or a dark look of the app whatever the system has (Settings
/// › App); the system's by default. Given to the windows themselves, so that
/// the sheets, the alerts and the menus over them have it too.
public enum AppAppearance: String, CaseIterable {
    case system, light, dark

    private static let key = "vpn4tv.appearance"

    @MainActor static var chosen: AppAppearance {
        get { UserDefaults.standard.string(forKey: key).flatMap(AppAppearance.init) ?? .system }
        set {
            UserDefaults.standard.set(newValue == .system ? nil : newValue.rawValue, forKey: key)
            apply()
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .system: "System Default"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    /// The app's own look was put on once: until then the system's is left alone.
    @MainActor private static var isOwn = false

    @MainActor static func apply() {
        guard isOwn || chosen != .system else { return }
        isOwn = true
        #if os(macOS)
            NSApp.appearance = switch chosen {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
        #else
            let style: UIUserInterfaceStyle = switch chosen {
            case .system: .unspecified
            case .light: .light
            case .dark: .dark
            }
            for scene in UIApplication.shared.connectedScenes {
                (scene as? UIWindowScene)?.windows.forEach { $0.overrideUserInterfaceStyle = style }
            }
        #endif
    }
}

public extension View {
    /// VPN4TV: at the root of each window.
    func vpn4tvAppearance() -> some View {
        onAppear { AppAppearance.apply() }
        #if !os(macOS)
            // Another window of the iPad.
            .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { _ in AppAppearance.apply() }
        #endif
    }
}
