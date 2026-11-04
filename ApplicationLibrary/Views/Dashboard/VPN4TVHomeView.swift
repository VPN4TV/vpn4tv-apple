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
    @State private var showServers = false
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
            Task {
                // Saved configs to the current generator's shape, once per build,
                // before anything reads them; a running tunnel takes the change.
                if await SavedConfigUpgrade.runIfNeeded(), profile.status.isConnectedStrict {
                    try? await profile.reloadService()
                }
                await reload()
            }
        }
        .onChangeCompat(of: scenePhase) { phase in
            if phase == .active { environments.connect() }
        }
        .onChangeCompat(of: profile.status) { status in
            // environments.connect() does nothing while the tunnel is down, so the
            // one from onAppear is lost when the user connects from this screen; the
            // servers then came only when something else reconnected the client.
            if status.isConnected {
                environments.connect()
            }
            if status.isConnectedStrict {
                FakeDnsHealthCheck.runIfNeeded(profile)
                RussiaDirectDnsCheck.runIfNeeded(profile)
            }
        }
        .onReceive(environments.commandClient.$groups) { groups in
            groupModel.setGroups(groups)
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
        .sheet(isPresented: $showServers) {
            NavigationStackCompat {
                VPN4TVServerListView(groupModel: groupModel, groupTag: serverGroup?.tag ?? "")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { showServers = false }
                        }
                    }
            }
            #if os(macOS)
            .frame(minWidth: 420, minHeight: 480)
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
                    .help("Update key")
                }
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
            } else if let sel = selectedProfile {
                Text(verbatim: sel.name)
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }

            // Expiry (and traffic for third-party subs) of the SELECTED config,
            // right under it — refreshed whenever the selection changes.
            if let sel = selectedProfile, let id = sel.id {
                SubscriptionInfoView(profileID: id, remoteURL: sel.remoteURL)
            }
        }
    }

    // MARK: - server selector

    // The current server as a button that opens the server list, as on Android
    // (Home → ServersScreen). A menu Picker here was rebuilt with every group update
    // and threw the user back to the top while scrolling through it.
    @ViewBuilder private var serverSelector: some View {
        if let group = serverGroup, !group.items.isEmpty {
            Button {
                showServers = true
            } label: {
                HStack(spacing: 8) {
                    Text(verbatim: group.selected)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let item = group.items.first(where: { $0.tag == group.selected }), item.urlTestDelay > 0 {
                        Text(item.delayString)
                            .foregroundStyle(item.delayColor)
                            .monospacedDigit()
                    }
                    Image(systemName: "chevron.right")
                        .font(.footnote.bold())
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.bordered)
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
                TrafficTotals()
            }
        }
    }

    // Session traffic totals only — no per-second speed (that reads as noise to
    // users, per product decision). Its own view, so the status that comes every
    // second redraws these two labels and not the whole Home.
    private struct TrafficTotals: View {
        @EnvironmentObject private var environments: ExtensionEnvironments
        @State private var status: LibboxStatusMessage?

        var body: some View {
            HStack(spacing: 20) {
                if let status {
                    Label(VTFormatBytes(status.uplinkTotal), systemImage: "arrow.up")
                    Label(VTFormatBytes(status.downlinkTotal), systemImage: "arrow.down")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .onReceive(environments.commandClient.statusPublisher) { status = $0 }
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
                // Likewise dns-ru for Russia direct's Russian names.
                await SharedPreferences.ruDirectDnsFallback.set(false)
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
            Label("Add key via Telegram →", systemImage: "paperplane.fill")
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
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
            let result = try await SubscriptionUpdater.update(sel)
            // Apply a changed config to the running tunnel. reloadService hands the
            // extension fresh start options from disk; a bare serviceReload would
            // only replay the config the tunnel started with.
            if result.changed, profile.status.isConnectedStrict {
                try? await profile.reloadService()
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
