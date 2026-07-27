import Libbox
import Library
import NetworkExtension
import SwiftUI

// VPN4TV: Android-style single-screen Home (clone of vpn4tv-native HomeScreen).
// Title + subscription card + big connect button + a pinned "Add VPN4TV
// subscription" button, with auto-onboarding on first launch (no profiles).
// Shown as the Dashboard tab content; the other tabs stay reachable.
@MainActor
public struct VPN4TVHomeView: View {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var environments: ExtensionEnvironments
    @EnvironmentObject private var profile: ExtensionProfile

    @State private var profiles: [Profile] = []
    @State private var selectedProfileID: Int64 = -1
    @State private var showOnboarding = false
    @State private var didAutoOnboard = false
    @State private var alert: AlertState?

    public init() {}

    private var selectedProfile: Profile? {
        profiles.first { $0.id == selectedProfileID } ?? profiles.first
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            Spacer(minLength: 24)
            connectSection
            Spacer(minLength: 24)
            addButton
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
        .alert($alert)
        .onAppear {
            environments.connect()
            Task { await reload() }
        }
        .onChangeCompat(of: scenePhase) { phase in
            if phase == .active { environments.connect() }
        }
        .onReceive(environments.profileUpdate) { _ in Task { await reload() } }
        .onReceive(environments.selectedProfileUpdate) { _ in Task { await reload() } }
        .sheet(isPresented: $showOnboarding, onDismiss: { Task { await reload() } }) {
            NavigationStackCompat {
                VPN4TVOnboardingView()
                    .environmentObject(environments)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { showOnboarding = false }
                        }
                    }
            }
            #if os(macOS)
            .frame(minWidth: 520, minHeight: 500)
            #endif
        }
    }

    // MARK: - header (title + subscription + optional profile picker)

    private var header: some View {
        VStack(spacing: 12) {
            Text("VPN4TV")
                .font(.largeTitle.bold())
                .frame(maxWidth: .infinity, alignment: .leading)

            if let sel = selectedProfile, let id = sel.id {
                SubscriptionInfoView(profileID: id, remoteURL: sel.remoteURL)
            }

            if profiles.count > 1 {
                Picker("Profile", selection: $selectedProfileID) {
                    ForEach(profiles, id: \.mustID) { p in
                        Text(p.name).tag(p.mustID)
                    }
                }
                .pickerStyle(.menu)
                .onChangeCompat(of: selectedProfileID) { id in
                    guard id != -1 else { return }
                    Task {
                        await SharedPreferences.selectedProfileID.set(id)
                        environments.selectedProfileUpdate.send()
                    }
                }
            }
        }
    }

    // MARK: - connect

    private var connectSection: some View {
        VStack(spacing: 20) {
            Text(statusText)
                .font(.title2.bold())
                .foregroundStyle(statusColor)

            Button {
                Task { await toggle() }
            } label: {
                Text(profile.status.isConnected ? "Disconnect" : "Connect")
                    .font(.headline)
                    .frame(maxWidth: 280)
                    .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(environments.emptyProfiles || !profile.status.isEnabled)
        }
    }

    private var statusText: String {
        switch profile.status {
        case .connected, .reasserting: return String(localized: "Connected")
        case .connecting: return String(localized: "Connecting")
        case .disconnecting: return String(localized: "Disconnecting")
        default: return String(localized: "Disconnected")
        }
    }

    private var statusColor: Color {
        switch profile.status {
        case .connected, .reasserting: return .green
        case .connecting, .disconnecting: return .yellow
        default: return .secondary
        }
    }

    private func toggle() async {
        do {
            if profile.status.isConnected {
                try await profile.stop()
            } else {
                try await profile.start()
            }
        } catch {
            let action = profile.status.isConnected ? "stop service" : "start service"
            alert = AlertState(action: action, error: error)
        }
    }

    // MARK: - pinned add-subscription button

    private var addButton: some View {
        Button {
            showOnboarding = true
        } label: {
            Label("Add VPN4TV subscription", systemImage: "qrcode")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
    }

    // MARK: - data

    private func reload() async {
        let list = (try? await ProfileManager.list()) ?? []
        let selected = await SharedPreferences.selectedProfileID.get()
        await MainActor.run {
            profiles = list
            selectedProfileID = list.contains(where: { $0.id == selected }) ? selected : (list.first?.id ?? -1)
            // Auto-onboard once on first launch when there are no subscriptions.
            if list.isEmpty, !didAutoOnboard {
                didAutoOnboard = true
                showOnboarding = true
            }
        }
    }
}
