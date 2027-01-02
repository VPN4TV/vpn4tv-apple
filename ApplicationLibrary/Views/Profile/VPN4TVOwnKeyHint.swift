import Library
import SwiftUI

/// VPN4TV: a key of ours that is on the device already. Whoever comes back
/// after paying needs no second one, the same link works again; the page for a
/// key says so and refreshes and connects with one button. As on Android and
/// Windows.
@MainActor
final class VPN4TVOwnKeyModel: ObservableObject {
    @Published private(set) var key: Profile?
    @Published private(set) var isRefreshing = false
    @Published private(set) var problem: String?

    func find() async {
        #if DEBUG
            if Variant.screenshotMode, UserDefaults.standard.string(forKey: "vpn4tv.shot") == "buy-again" {
                key = Profile(id: 1, name: "VPN4TV Premium", type: .remote, path: "", remoteURL: "https://api.vpn4tv.com/")
                return
            }
        #endif
        let own = ((try? await ProfileManager.listRemote()) ?? []).filter { InfraAnchor.isOurs($0.remoteURL) }
        let selected = await SharedPreferences.selectedProfileID.get()
        key = own.first { $0.id == selected } ?? own.first
    }

    /// True when the key is good: the page has nothing more to do.
    func refresh(environments: ExtensionEnvironments) async -> Bool {
        guard let key, let id = key.id, !isRefreshing else { return false }
        isRefreshing = true
        problem = nil
        defer { isRefreshing = false }
        do {
            let result = try await SubscriptionUpdater.update(key)
            if result.userInfo?.isExpired == true {
                problem = "\(key.name): \(String(localized: "Expired"))"
                return false
            }
            await SharedPreferences.selectedProfileID.set(id)
            environments.profileUpdate.send()
            environments.selectedProfileUpdate.send()
            // A running tunnel takes the key as it is now.
            try await environments.applySelectedProfile()
            return true
        } catch {
            problem = "\(String(localized: "Couldn't Update the Key")): \(error.localizedDescription)"
            return false
        }
    }
}

struct VPN4TVOwnKeyHint: View {
    @ObservedObject var model: VPN4TVOwnKeyModel
    let refresh: () -> Void

    var body: some View {
        if model.key != nil {
            VStack(alignment: .leading, spacing: 10) {
                Text("Your key is already here: there is no need to add it again.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let problem = model.problem {
                    Text(verbatim: problem)
                        .font(.footnote)
                        .foregroundStyle(Color.vpn4tvFailure)
                }
                Button(action: refresh) {
                    HStack(spacing: 8) {
                        if model.isRefreshing {
                            ProgressView()
                            #if !os(tvOS)
                                .controlSize(.small)
                            #endif
                        }
                        Text("Refresh and Connect")
                            .fontWeight(.medium)
                    }
                    #if !os(tvOS)
                    .frame(maxWidth: .infinity)
                    #endif
                }
                .disabled(model.isRefreshing)
                #if !os(tvOS)
                    .buttonStyle(.bordered)
                    .tint(.accentColor)
                    .controlSize(.large)
                #endif
                    .accessibilityIdentifier("vpn4tv.refreshAndConnect")
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .vpn4tvCard()
        }
    }
}
