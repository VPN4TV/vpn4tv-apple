import Foundation
import Security

// VPN4TV: Swift port of com.vpn4tv.app.converter.HwidService.
// Stable per-install id (UUID, hyphens stripped) persisted in the App-Group
// preferences (settings.db) so the app and the NE agree, sent as x-hwid on
// subscription/poll requests. Not in the Keychain on iOS and macOS — faithful
// to Android, which does not survive a reinstall. On tvOS settings.db lives in
// Library/Caches, which the system may purge: there the Keychain holds the id
// and settings.db is a copy (the value kept so far moves to the Keychain as it is).
public enum HwidService {
    private static var cached: String?

    public static func get() async -> String {
        if let cached { return cached }
        var value = await SharedPreferences.vpn4tvHwid.get()
        #if os(tvOS)
            if let kept = HwidKeychain.read(), !kept.isEmpty {
                if kept != value {
                    await SharedPreferences.vpn4tvHwid.set(kept)
                }
                value = kept
            } else if !value.isEmpty {
                HwidKeychain.write(value)
            }
        #endif
        if value.isEmpty {
            value = UUID().uuidString.replacingOccurrences(of: "-", with: "")
            await SharedPreferences.vpn4tvHwid.set(value)
            #if os(tvOS)
                HwidKeychain.write(value)
            #endif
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

#if os(tvOS)
    // VPN4TV: the HWID as a generic password in the app group's keychain
    // access group (the app and its extensions share it), readable after the
    // first unlock, never synced to other devices through iCloud.
    private enum HwidKeychain {
        private static let service = "vpn4tv"
        private static let account = "hwid"

        private static func query(accessGroup: String?) -> [String: Any] {
            var query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecAttrSynchronizable as String: false,
            ]
            if let accessGroup {
                query[kSecAttrAccessGroup as String] = accessGroup
            }
            return query
        }

        static func read() -> String? {
            var search = query(accessGroup: nil)
            search[kSecReturnData as String] = true
            search[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess,
                  let data = item as? Data
            else { return nil }
            return String(data: data, encoding: .utf8)
        }

        static func write(_ value: String) {
            let data = Data(value.utf8)
            for group in [FilePath.groupName, nil] as [String?] {
                var item = query(accessGroup: group)
                item[kSecValueData as String] = data
                item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
                var status = SecItemAdd(item as CFDictionary, nil)
                if status == errSecDuplicateItem {
                    status = SecItemUpdate(query(accessGroup: group) as CFDictionary,
                                           [kSecValueData as String: data] as CFDictionary)
                }
                // A build without the app group as an access group: the app's own.
                if status != errSecMissingEntitlement { return }
            }
        }
    }
#endif
