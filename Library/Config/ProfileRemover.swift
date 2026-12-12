import Foundation

// VPN4TV: deleting a profile from the Keys screen. Upstream's
// ProfileManager.delete removes only the database row: the config, its bridge
// sidecars and the preferences kept per profile stayed behind, and as a new
// profile may get the id (and so the config path) of a deleted one, it then
// showed the old expiry and Russia direct state. The tvOS subscription backup
// follows. A deleted selection moves to the first remaining profile; the
// caller applies it to the tunnel (ExtensionEnvironments.applySelectedProfile,
// or applyNoProfile when none is left).
public enum ProfileRemover {
    public struct Outcome {
        /// The deleted profile was the selected one.
        public let selectionChanged: Bool
        /// Profiles left after the deletion.
        public let remaining: Int
    }

    public static func remove(_ profile: Profile) async throws -> Outcome {
        guard let id = profile.id else { return Outcome(selectionChanged: false, remaining: (try? await ProfileManager.list().count) ?? 0) }
        // VPN4TV: the suggestions the app donated for this key, and for its
        // servers no other key has, go with it (iOS 17 and later); its
        // servers are read before its config is deleted.
        #if os(iOS)
            var donatedServers: [String] = []
            if #available(iOS 17.0, *) {
                donatedServers = await VPN4TVIntentDonations.servers(of: profile)
            }
        #endif
        try await ProfileManager.delete(by: id)
        #if os(iOS)
            if #available(iOS 17.0, *) {
                VPN4TVIntentDonations.keyDeleted(id: id, servers: donatedServers)
            }
        #endif
        if profile.type != .icloud, !profile.path.isEmpty {
            let configPath = FilePath.sharedDirectory.appendingPathComponent(profile.path).path
            await BlockingIO.run {
                for path in [
                    configPath,
                    ConfigGenerator.xraySidecarPath(configPath),
                    ConfigGenerator.outlineSidecarPath(configPath),
                    ConfigGenerator.wireproxySidecarPath(configPath),
                    ConfigGenerator.olcrtcSidecarPath(configPath),
                    ConfigGenerator.ttSidecarPath(configPath),
                    ServersOrder.recordPath(configPath),
                ] where FileManager.default.fileExists(atPath: path) {
                    try? FileManager.default.removeItem(atPath: path)
                }
            }
        }
        await SubscriptionInfo.forget(profileID: id)
        let remaining = (try? await ProfileManager.list()) ?? []
        let selectionChanged = await SharedPreferences.selectedProfileID.get() == id
        if selectionChanged {
            await SharedPreferences.selectedProfileID.set(remaining.first?.id)
        }
        await SubscriptionBackup.profilesChanged()
        return Outcome(selectionChanged: selectionChanged, remaining: remaining.count)
    }

    /// Rename: the backup keeps the name too.
    public static func rename(_ profile: Profile, to name: String) async throws {
        profile.name = name
        try await ProfileManager.update(profile)
        await SubscriptionBackup.profilesChanged()
    }
}
