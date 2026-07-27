import Foundation
import GRDB
import Libbox

public extension Profile {
    nonisolated func updateRemoteProfile() async throws {
        if type != .remote {
            return
        }
        // VPN4TV: the remote URL returns a subscription (proxy URIs / Xray-JSON /
        // base64 / AmneziaVPN vpn://), NOT a sing-box config. Route every update
        // path (auto ProfileUpdateTask, ProfileCard, ProfilePickerSheet,
        // EditProfileViewModel, IntentsExtension) through the same converter
        // onboarding uses — the old code wrote the body verbatim, which produced
        // an invalid config for VPN4TV profiles.
        try await SubscriptionUpdater.update(self)
        try await onProfileUpdated()
    }

    nonisolated func onProfileUpdated() async throws {
        if await SharedPreferences.selectedProfileID.get() == id {
            if let profile = try? await ExtensionProfile.load() {
                if await profile.status == .connected {
                    try await profile.reloadService()
                }
            }
        }
    }
}
