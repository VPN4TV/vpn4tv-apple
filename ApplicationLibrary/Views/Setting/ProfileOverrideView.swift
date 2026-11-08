import Library
import SwiftUI

// VPN4TV: Settings › Advanced Settings › Routes (upstream's Profile Override):
// the routes the tunnel sets up, labelled by what they do (HIG, writing: no
// technical terms without a definition). Upstream's "Hide VPN Icon" is gone
// together with what it did (App Review 2.5.9: an app must not alter native
// interface elements such as the system's VPN icon).
public struct ProfileOverrideView: View {
    @EnvironmentObject private var environments: ExtensionEnvironments
    @State private var isLoading = true
    @State private var alert: AlertState?
    @State private var autoRouteUseSubRangesByDefault = false
    @State private var excludeAPNsRoute = false

    public init() {}
    public var body: some View {
        Group {
            if isLoading {
                ProgressView().onAppear {
                    Task {
                        await loadSettings()
                    }
                }
            } else {
                FormView {
                    FormToggle("No Default Route", Self.noDefaultRouteHint, $autoRouteUseSubRangesByDefault) { newValue in
                        await SharedPreferences.autoRouteUseSubRangesByDefault.set(newValue)
                        await reloadService()
                    }

                    FormToggle("Apple's network bypasses the VPN", "Apple's addresses (17.0.0.0/8) and its notification service are reached directly, not through the VPN.", $excludeAPNsRoute) { newValue in
                        await SharedPreferences.excludeAPNsRoute.set(newValue)
                        await reloadService()
                    }

                    // VPN4TV: red by its role, not painted. No question: what
                    // it resets is on this page and can be switched back.
                    FormButton(role: .destructive) {
                        Task {
                            await SharedPreferences.resetProfileOverride()
                            await reloadService()
                            isLoading = true
                        }
                    } label: {
                        Label("Reset settings", systemImage: "arrow.counterclockwise")
                    }
                }
            }
        }
        // VPN4TV: a title under 15 characters (HIG, toolbars › titles):
        // «Переопределение конфигурации» filled the bar.
        .navigationTitle("Routes")
        .alert($alert)
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    /// Internet Sharing is the Mac's: the note about it only there.
    private static var noDefaultRouteHint: LocalizedStringKey {
        #if os(macOS)
            "Internet traffic enters the VPN through several routes instead of one default route. Helps when HomeKit accessories stop responding while the VPN is on. On a Mac this stops Internet Sharing from working."
        #else
            "Internet traffic enters the VPN through several routes instead of one default route. Helps when HomeKit accessories stop responding while the VPN is on."
        #endif
    }

    private func reloadService() async {
        guard let profile = environments.extensionProfile, profile.status.isConnected else {
            return
        }
        do {
            try await profile.reloadService()
        } catch {
            alert = AlertState(action: "reload service", error: error)
        }
    }

    @MainActor
    private func loadSettings() async {
        autoRouteUseSubRangesByDefault = await SharedPreferences.autoRouteUseSubRangesByDefault.get()
        excludeAPNsRoute = await SharedPreferences.excludeAPNsRoute.get()
        isLoading = false
    }
}
