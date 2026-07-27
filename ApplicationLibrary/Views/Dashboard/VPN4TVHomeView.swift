import Combine
import Libbox
import Library
import NetworkExtension
import SwiftUI

// VPN4TV: Android-style single-screen Home (clone of vpn4tv-native HomeScreen).
// Title + subscription card + server selector + big connect button + a pinned
// "Add VPN4TV subscription" button, with a manual subscription-update action and
// auto-onboarding on first launch (no profiles). Shown as the Dashboard tab
// content; the other tabs stay reachable.
@MainActor
public struct VPN4TVHomeView: View {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var environments: ExtensionEnvironments
    @EnvironmentObject private var profile: ExtensionProfile
    @StateObject private var groupModel = GroupListViewModel()

    @State private var profiles: [Profile] = []
    @State private var selectedProfileID: Int64 = -1
    @State private var showOnboarding = false
    @State private var didAutoOnboard = false
    @State private var isUpdating = false
    @State private var status: LibboxStatusMessage?
    @State private var alert: AlertState?

    public init() {}

    private var selectedProfile: Profile? {
        profiles.first { $0.id == selectedProfileID } ?? profiles.first
    }

    // The user-facing outbound group to switch servers with (the "select"
    // selector, else the first selectable group).
    private var serverGroup: OutboundGroup? {
        groupModel.groups.first { $0.type == "selector" && $0.selectable }
            ?? groupModel.groups.first { $0.selectable }
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            Spacer(minLength: 16)
            connectSection
            Spacer(minLength: 16)
            addButton
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
        .alert($alert)
        .onAppear {
            environments.connect()
            groupModel.connect()
            Task { await reload() }
        }
        .onChangeCompat(of: scenePhase) { phase in
            if phase == .active { environments.connect() }
        }
        .onChangeCompat(of: profile.status) { status in
            if status.isConnectedStrict { FakeDnsHealthCheck.runIfNeeded(profile) }
        }
        .onReceive(environments.commandClient.$groups) { groups in
            groupModel.setGroups(groups)
        }
        .onReceive(environments.commandClient.statusPublisher) { status = $0 }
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

    // MARK: - header (title + update + subscription + profile picker)

    private var header: some View {
        VStack(spacing: 12) {
            HStack {
                Text("VPN4TV")
                    .font(.largeTitle.bold())
                Spacer()
                if selectedProfile?.remoteURL?.isEmpty == false {
                    Button {
                        Task { await updateSubscription() }
                    } label: {
                        if isUpdating {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .disabled(isUpdating)
                    .help("Update subscription")
                }
            }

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

    // MARK: - server selector

    @ViewBuilder private var serverSelector: some View {
        if let group = serverGroup, !group.items.isEmpty {
            let selectedItem = group.items.first { $0.tag == group.selected }
            HStack {
                Text("Server")
                    .foregroundStyle(.secondary)
                Spacer()
                Menu {
                    ForEach(group.items, id: \.tag) { item in
                        Button {
                            groupModel.selectOutbound(groupTag: group.tag, outboundTag: item.tag)
                        } label: {
                            let delay = item.urlTestDelay > 0 ? " · \(item.delayString)" : ""
                            if item.tag == group.selected {
                                Label(item.tag + delay, systemImage: "checkmark")
                            } else {
                                Text(item.tag + delay)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(group.selected.isEmpty ? "auto" : group.selected)
                            .lineLimit(1)
                            .layoutPriority(1)
                        if let selectedItem, selectedItem.urlTestDelay > 0 {
                            Circle().fill(selectedItem.delayColor).frame(width: 7, height: 7)
                            Text(selectedItem.delayString)
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .fixedSize()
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

            if profile.status.isConnectedStrict {
                serverSelector
                    .frame(maxWidth: 360)
                trafficTotals
            }
        }
    }

    // Session traffic totals only — no per-second speed (that reads as noise to
    // users, per product decision).
    @ViewBuilder private var trafficTotals: some View {
        if let status {
            HStack(spacing: 20) {
                Label(VTFormatBytes(status.uplinkTotal), systemImage: "arrow.up")
                Label(VTFormatBytes(status.downlinkTotal), systemImage: "arrow.down")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .monospacedDigit()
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
                // User-initiated connect: re-enable FakeDNS (clear a prior
                // session's self-heal auto-disable) so it's retried on this network.
                await SharedPreferences.fakeDnsAutoDisabled.set(false)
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

    // MARK: - actions

    private func updateSubscription() async {
        guard let sel = selectedProfile, !isUpdating else { return }
        isUpdating = true
        defer { isUpdating = false }
        do {
            try await SubscriptionUpdater.update(sel)
            // Reload the running tunnel so the new config takes effect live.
            if profile.status.isConnectedStrict {
                try? await BlockingIO.run {
                    try CommandTarget.standaloneClient().serviceReload()
                }
            }
            environments.profileUpdate.send()
            await reload()
        } catch {
            alert = AlertState(action: "update subscription", error: error)
        }
    }

    private func reload() async {
        let list = (try? await ProfileManager.list()) ?? []
        let selected = await SharedPreferences.selectedProfileID.get()
        await MainActor.run {
            profiles = list
            selectedProfileID = list.contains(where: { $0.id == selected }) ? selected : (list.first?.id ?? -1)
            if list.isEmpty, !didAutoOnboard {
                didAutoOnboard = true
                showOnboarding = true
            }
        }
    }
}
