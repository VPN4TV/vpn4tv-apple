import Foundation
import os

private let logger = Logger(category: "SubscriptionBackup")

// VPN4TV: tvOS keeps settings.db and configs/ under Library/Caches
// (FilePath.sharedDirectory), which the system may purge while the app is not
// running. The subscription links and which one is selected are also kept in
// the app group's UserDefaults, persistent on tvOS (a few hundred bytes), and
// come back from there at launch when the database is empty, instead of the
// app opening as if newly installed. The HWID survives in the Keychain
// (HwidService). Keys pasted as text (local profiles) are not kept. Other
// platforms keep their database in persistent storage: nothing happens there.
public enum SubscriptionBackup {
    private static let key = "vpn4tv_subscription_backup"

    private struct Entry: Codable {
        let name: String
        let url: String
        let interval: Int32
        let selected: Bool
    }

    @MainActor private static var launchCheck: Task<Bool, Never>?

    /// Call whenever the profile list is read for display. The first call of
    /// a launch brings the subscriptions back if the database is empty and the
    /// backup is not, and returns true (read the list again); every other call
    /// writes the backup from the database, so a profile the user removed
    /// stays removed.
    @MainActor
    public static func sync() async -> Bool {
        #if os(tvOS)
            if let launchCheck {
                _ = await launchCheck.value
            } else {
                let check = Task { await restoreIfEmpty() }
                launchCheck = check
                if await check.value { return true }
            }
            await save()
        #endif
        return false
    }

    /// VPN4TV: after a profile was deleted or renamed outside Home: the backup
    /// follows at once, so a purge right after does not bring a deleted
    /// subscription back. Never restores.
    @MainActor
    public static func profilesChanged() async {
        #if os(tvOS)
            if let launchCheck {
                _ = await launchCheck.value
            }
            await save()
        #endif
    }

    private static var store: UserDefaults? {
        UserDefaults(suiteName: FilePath.groupName)
    }

    private static func save() async {
        guard let list = try? await ProfileManager.list() else { return }
        let selected = await SharedPreferences.selectedProfileID.get()
        let entries = list.compactMap { profile -> Entry? in
            guard profile.type == .remote, let url = profile.remoteURL, !url.isEmpty else { return nil }
            return Entry(name: profile.name, url: url, interval: profile.autoUpdateInterval, selected: profile.id == selected)
        }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        if store?.data(forKey: key) != data {
            store?.set(data, forKey: key)
        }
    }

    /// The profiles come back as remote profiles with an empty config and an
    /// old update time: Home's refresh on opening fetches the selected one at
    /// once, a connect fetches an empty config before it starts.
    private static func restoreIfEmpty() async -> Bool {
        guard let data = store?.data(forKey: key),
              let entries = try? JSONDecoder().decode([Entry].self, from: data), !entries.isEmpty,
              let list = try? await ProfileManager.list(), list.isEmpty
        else { return false }
        var selectedID: Int64?
        var firstID: Int64?
        do {
            for entry in entries {
                let nextID = try await ProfileManager.nextID()
                let relPath = "configs/config_\(nextID).json"
                try await BlockingIO.run {
                    let dir = FilePath.sharedDirectory.appendingPathComponent("configs", isDirectory: true)
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    try "".write(to: FilePath.sharedDirectory.appendingPathComponent(relPath), atomically: true, encoding: .utf8)
                }
                let profile = Profile(
                    name: entry.name, type: .remote, path: relPath, remoteURL: entry.url,
                    autoUpdate: true, autoUpdateInterval: entry.interval, lastUpdated: .distantPast
                )
                try await ProfileManager.create(profile)
                firstID = firstID ?? profile.id
                if entry.selected { selectedID = profile.id }
            }
        } catch {
            logger.error("restore subscriptions: \(error.localizedDescription)")
        }
        guard let id = selectedID ?? firstID else { return false }
        await SharedPreferences.selectedProfileID.set(id)
        logger.info("restored \(entries.count) subscription(s) after the database was cleared")
        return true
    }
}
