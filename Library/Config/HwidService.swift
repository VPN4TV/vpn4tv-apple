import Foundation

// VPN4TV: Swift port of com.vpn4tv.app.converter.HwidService.
// Stable per-install id (UUID, hyphens stripped) persisted in the App-Group
// preferences so the app and the NE agree, sent as x-hwid on subscription/poll
// requests. UserDefaults-backed (not Keychain) — faithful to Android, which does
// not survive a reinstall.
public enum HwidService {
    private static var cached: String?

    public static func get() async -> String {
        if let cached { return cached }
        var value = await SharedPreferences.vpn4tvHwid.get()
        if value.isEmpty {
            value = UUID().uuidString.replacingOccurrences(of: "-", with: "")
            await SharedPreferences.vpn4tvHwid.set(value)
        }
        cached = value
        return value
    }

    public static var deviceOS: String {
        #if os(tvOS)
            return "tvOS"
        #elseif os(macOS)
            return "macOS"
        #else
            return "iOS"
        #endif
    }

    /// Headers sent on every subscription/poll request. x-device-os is also the
    /// switch the backend keys on to tailor the returned config per platform.
    public static func deviceHeaders() async -> [String: String] {
        [
            "x-hwid": await get(),
            "x-device-os": deviceOS,
            "x-ver-os": Bundle.main.version,
            // The app version in its own header — see the desktop client: the
            // backend gates protocols on it, and x-ver-os means the OS version
            // on Android, so it cannot carry both.
            "x-app-ver": Bundle.main.version,
            "User-Agent": "VPN4TV-Apple/\(Bundle.main.version)",
        ]
    }
}
