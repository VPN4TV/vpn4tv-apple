import Foundation
import NetworkExtension

/// VPN4TV: keeps Apple TV's Top Shelf (TopShelfExtension: a row of the key's
/// servers to connect to from the Home Screen) in step with the app, through
/// the snapshot in the App Group (VPN4TVTopShelfSnapshot): the selected key's
/// servers and its expiry (Home's reload, the background update of the keys),
/// the server the running core uses (ExtensionEnvironments, from its groups)
/// and the tunnel's state (ExtensionEnvironments). After each change the
/// system is told the row changed (contentDidChange) and asks the extension
/// for it again. Only on tvOS: elsewhere these do nothing.
@MainActor
public enum VPN4TVTopShelf {
    /// TVTopShelfContentProvider.topShelfContentDidChange(), set by the TV
    /// app as it launches (SFT's ApplicationDelegate). Not called from here
    /// directly: the tunnel's extension loads this library too, and has no
    /// reason to load TVServices with it.
    public static var contentDidChange: (() -> Void)?

    /// The selected key, as Home has it (the selected one, else the first):
    /// its servers from its configuration, and when it stops working. No key:
    /// no servers, and the extension gives the system no row. A key list or a
    /// configuration that cannot be read now (one being rewritten) changes
    /// nothing: the row keeps what it shows.
    public static func refreshKey() async {
        #if os(tvOS)
            guard !Variant.screenshotMode, let profiles = try? await ProfileManager.list() else { return }
            let selectedID = await SharedPreferences.selectedProfileID.get()
            guard let key = profiles.first(where: { $0.id == selectedID }) ?? profiles.first else {
                update {
                    $0.servers = []
                    $0.expires = nil
                }
                return
            }
            guard let tags = await servers(of: key) else { return }
            var expires: Date?
            if let expire = await SubscriptionInfo.load(profileID: key.mustID)?.expireEpochSec, expire > 0 {
                expires = Date(timeIntervalSince1970: TimeInterval(expire))
            }
            update {
                $0.servers = tags
                $0.expires = expires
            }
        #endif
    }

    /// The selector's choice and, on «Авто», its pick, from the groups of the
    /// running core (ExtensionEnvironments.recordServer).
    public static func recordServer(selected: String, autoPick: String?) {
        #if os(tvOS)
            guard !Variant.screenshotMode, !selected.isEmpty else { return }
            update {
                $0.selected = selected
                $0.autoPick = selected == VPN4TVTopShelfSnapshot.autoTag ? autoPick : nil
            }
        #endif
    }

    /// The tunnel's status as the app sees it change.
    public static func recordStatus(_ status: NEVPNStatus) {
        #if os(tvOS)
            guard !Variant.screenshotMode else { return }
            let state: VPN4TVTopShelfSnapshot.State
            switch status {
            case .connected, .reasserting:
                state = .connected
            case .connecting:
                state = .connecting
            case .disconnecting:
                state = .disconnecting
            default:
                state = .disconnected
            }
            update { $0.state = state }
        #endif
    }

    /// The servers of a key: the members of the selector Home switches
    /// servers with, from its configuration; none when it has no selector,
    /// nil when it cannot be read.
    public nonisolated static func servers(of key: Profile) async -> [String]? {
        guard let content = try? await key.readAsync() else { return nil }
        return await Task.detached(priority: .utility) {
            VPN4TVTopShelf.servers(inConfig: content) ?? []
        }.value
    }

    /// The members of the "select" selector, else of the first selector, as
    /// ConfigGenerator writes them ("auto" first) and as Home's server list
    /// shows them (VPN4TVHomeView.serverGroup).
    nonisolated static func servers(inConfig content: String) -> [String]? {
        guard let data = content.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let outbounds = root["outbounds"] as? [[String: Any]]
        else {
            return nil
        }
        let selectors = outbounds.filter { $0["type"] as? String == "selector" }
        guard let selector = selectors.first(where: { $0["tag"] as? String == "select" }) ?? selectors.first else {
            return nil
        }
        return selector["outbounds"] as? [String]
    }

    #if os(tvOS)
        /// Keeps the change and tells the system, when it changed something.
        private static func update(_ change: (inout VPN4TVTopShelfSnapshot) -> Void) {
            var snapshot = VPN4TVTopShelfSnapshot.load() ?? VPN4TVTopShelfSnapshot()
            change(&snapshot)
            if snapshot.save() {
                contentDidChange?()
            }
        }
    #endif
}
