import Foundation
import GRDB
import Libbox

public extension Profile {
    /// VPN4TV: `pastTunnelFirst` as in SubscriptionInfo.fetch, for the refresh the key server called for.
    nonisolated func updateRemoteProfile(pastTunnelFirst: Bool = false) async throws {
        if type != .remote {
            return
        }
        // VPN4TV: the remote URL returns a subscription (proxy URIs / Xray-JSON /
        // base64 / AmneziaVPN vpn://), NOT a sing-box config. Route every update
        // path (auto ProfileUpdateTask, ProfileCard, ProfilePickerSheet,
        // EditProfileViewModel, IntentsExtension) through the same converter
        // onboarding uses — the old code wrote the body verbatim, which produced
        // an invalid config for VPN4TV profiles.
        // Reload a running tunnel only for a changed config: a reload drops every
        // connection, and the hourly updates mostly bring nothing new.
        if try await SubscriptionUpdater.update(self, pastTunnelFirst: pastTunnelFirst).changed {
            try await onProfileUpdated()
        }
    }

    nonisolated func onProfileUpdated() async throws {
        if await SharedPreferences.selectedProfileID.get() == id {
            if let profile = try? await ExtensionProfile.load() {
                // VPN4TV: a stopped tunnel gets fresh saved start options, so a
                // start by the system (Control Center, on-demand) runs the new
                // config, not the one of the last start from the app.
                try await profile.applyProfileChange()
            }
        }
    }
}
