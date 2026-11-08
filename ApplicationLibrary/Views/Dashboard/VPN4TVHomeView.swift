import Combine
import Libbox
import Library
import NetworkExtension
import SwiftUI

// VPN4TV: Android-style single-screen Home (clone of vpn4tv-native HomeScreen).
// Title + subscription card + server selector + big connect button + a pinned
// "Add a VPN4TV key" button, with a manual subscription-update action and
// auto-onboarding on first launch (no profiles). Shown as the Dashboard tab
// content; the other tabs stay reachable.
@MainActor
public struct VPN4TVHomeView: View {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var environments: ExtensionEnvironments
    @EnvironmentObject private var profile: ExtensionProfile
    @StateObject private var groupModel = GroupListViewModel()

    @State private var profiles: [Profile] = []
    /// VPN4TV: the list was read once: before that, an empty list says nothing.
    @State private var profilesLoaded = false
    @State private var selectedProfileID: Int64 = -1
    @State private var showOnboarding = false
    @State private var didAutoOnboard = false
    // VPN4TV: the data notice comes before anything else on first use, the
    // automatic onboarding after it.
    @State private var showDataNotice = false
    @State private var isUpdating = false
    @State private var showServers = false
    @State private var showProfiles = false
    @State private var alert: AlertState?
    /// Connect was pressed and the system has not reported the start yet: the
    /// options take a few seconds to prepare before the status moves.
    @State private var isStarting = false
    /// VPN4TV: expiry and traffic of the selected subscription, as kept by the
    /// last update: Home owns it, so an update, a profile change or a connect
    /// shows the new state at once.
    @State private var subscriptionInfo: SubscriptionUserInfo?
    /// VPN4TV: a changed config came while a start was on its way, which may
    /// have read the old one: the tunnel reloads once it is up.
    @State private var reloadWhenConnected = false
    #if os(tvOS)
        /// VPN4TV: Connect takes the focus when Home opens, as Android's
        /// connectFocus.requestFocus().
        private enum HomeFocus: Hashable {
            case connect
        }

        @FocusState private var focus: HomeFocus?
    #endif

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
        // VPN4TV: scrolls when it does not fit (iPhone landscape, large text,
        // a small phone), and still fills the screen with the spacers when it
        // does; one column at most ~420 pt wide on the iPad and the Mac.
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    header
                    Spacer(minLength: 16)
                    connectSection
                    Spacer(minLength: 16)
                    addButton
                }
                #if !os(tvOS)
                .frame(maxWidth: 420)
                #endif
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
        }
        #if os(tvOS)
        .defaultFocus($focus, .connect)
        #endif
        .alert($alert)
        .onAppear {
            environments.connect()
            groupModel.connect()
            Task {
                if !VPN4TVDataNoticeView.shown {
                    showDataNotice = true
                }
                // Saved configs to the current generator's shape, once per build,
                // before anything reads them; a running tunnel takes the change,
                // a stopped one gets fresh saved start options.
                if await SavedConfigUpgrade.runIfNeeded() {
                    do {
                        try await profile.applyProfileChange()
                    } catch {
                        alert = AlertState(action: "reload service", error: error)
                    }
                }
                await reload()
                refreshSubscriptionIfStale()
            }
            refreshDnsProbe()
        }
        .onChangeCompat(of: scenePhase) { phase in
            if phase == .active {
                environments.connect()
                refreshDnsProbe()
                Task {
                    await reload()
                    refreshSubscriptionIfStale()
                }
            }
        }
        .onChangeCompat(of: profile.status) { status in
            // The system's status takes over from the pressed button.
            if status != .disconnected {
                isStarting = false
            }
            // environments.connect() does nothing while the tunnel is down, so the
            // one from onAppear is lost when the user connects from this screen; the
            // servers then came only when something else reconnected the client.
            if status.isConnected {
                environments.connect()
            }
            // VPN4TV: a start may have refreshed an expired key first.
            if status == .connected {
                Task { await loadSubscriptionInfo() }
                if reloadWhenConnected {
                    reloadWhenConnected = false
                    Task {
                        do {
                            try await profile.applyProfileChange()
                        } catch {
                            alert = AlertState(action: "reload service", error: error)
                        }
                    }
                }
            }
            // The FakeDNS and dns-ru self-checks arm in ExtensionEnvironments,
            // whatever started the tunnel.
        }
        .onReceive(environments.commandClient.$groups) { groups in
            groupModel.setGroups(groups)
        }
        .onReceive(environments.profileUpdate) { _ in Task { await reload() } }
        .onReceive(environments.selectedProfileUpdate) { _ in Task { await reload() } }
        // VPN4TV: what the app sends, before first use (App Review 5.4): once
        // after an install, and closing it however it is closed counts.
        .platformSheet(isPresented: $showDataNotice, size: .init(minWidth: 520, minHeight: 560), onDismiss: {
            VPN4TVDataNoticeView.shown = true
            Task { await reload() }
        }) {
            // Closable any way (Menu on the remote, a swipe): never a trap.
            VPN4TVDataNoticeView(onContinue: { showDataNotice = false })
        }
        // VPN4TV: platformSheet, a full screen on tvOS: since tvOS 26 a sheet is
        // a narrow card, and the onboarding's QR, code and text did not fit it.
        // VPN4TV: on tvOS the remote's Back closes these screens, and the HIG
        // wants a close button in the content, not on the top bar (modality):
        // the onboarding has its own, the lists need none.
        .platformSheet(isPresented: $showOnboarding, size: .init(minWidth: 520, minHeight: 500), onDismiss: { Task { await reload() } }) {
            VPN4TVOnboardingView()
                .environmentObject(environments)
            #if !os(tvOS)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { showOnboarding = false }
                            .accessibilityIdentifier("vpn4tv.sheetDone")
                    }
                }
            #endif
        }
        .platformSheet(isPresented: $showServers, size: .init(minWidth: 420, minHeight: 480)) {
            VPN4TVServerListView(groupModel: groupModel, groupTag: serverGroup?.tag ?? "")
            #if !os(tvOS)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { showServers = false }
                            .accessibilityIdentifier("vpn4tv.sheetDone")
                    }
                }
            #endif
        }
        .platformSheet(isPresented: $showProfiles, size: .init(minWidth: 420, minHeight: 480)) {
            VPN4TVProfilesView()
                .environmentObject(environments)
            #if !os(tvOS)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { showProfiles = false }
                            .accessibilityIdentifier("vpn4tv.sheetDone")
                    }
                }
            #endif
        }
    }

    // MARK: - header (title + update + subscription + subscriptions button)

    private var header: some View {
        VStack(spacing: 12) {
            // VPN4TV: no app name over the TV's Home (HIG: no window titled with
            // the app's name, no logo throughout the app); the update is a
            // labelled button in the centre column (below): the focus engine
            // could not reach an icon at the right edge from the centred
            // controls, and it showed no text.
            #if !os(tvOS)
                HStack {
                    Text("VPN4TV")
                        .font(.largeTitle.bold())
                    Spacer()
                    if canUpdateSelected {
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
                        .accessibilityLabel("Update key")
                    }
                }
            #endif

            // VPN4TV: the subscription's name opens the subscriptions screen,
            // where it is switched, updated, renamed or deleted (Android's
            // Home → Подписки); the picker here could only switch.
            if let sel = selectedProfile {
                Button {
                    showProfiles = true
                } label: {
                    HStack(spacing: 8) {
                        Text(verbatim: sel.name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Image(systemName: "chevron.right")
                            .font(.footnote.bold())
                            .foregroundStyle(.secondary)
                    }
                    .font(.headline)
                }
                .buttonStyle(.bordered)
                .accessibilityHint(Text("Keys"))
                .accessibilityIdentifier("vpn4tv.keys")
            } else if profilesLoaded {
                // VPN4TV: as Android's "Подписка не настроена"; Connect opens
                // onboarding then.
                Text("No key added")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }

            #if os(tvOS)
                if canUpdateSelected {
                    Button {
                        Task { await updateSubscription() }
                    } label: {
                        HStack(spacing: 10) {
                            if isUpdating {
                                ProgressView()
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                            Text("Update key")
                        }
                    }
                    .disabled(isUpdating)
                }
            #endif

            // Expiry (and traffic for third-party subs) of the SELECTED config,
            // right under it — refreshed with the selection, every update and
            // every connect.
            if let sel = selectedProfile, sel.id != nil {
                SubscriptionInfoView(info: subscriptionInfo, remoteURL: sel.remoteURL)
            }
        }
    }

    private var canUpdateSelected: Bool {
        selectedProfile?.remoteURL?.isEmpty == false
    }

    // MARK: - server selector

    /// VPN4TV: "auto" is the urltest group: it reads "Авто — <its pick>" with
    /// the pick's delay, not the bare tag; any other server, its name and delay.
    private func serverLabel(_ group: OutboundGroup) -> (title: String, delay: OutboundGroupItem?) {
        guard group.selected == "auto" else {
            return (group.selected, group.items.first { $0.tag == group.selected })
        }
        guard let auto = groupModel.groups.first(where: { $0.tag == "auto" }), !auto.selected.isEmpty else {
            return (String(localized: "Auto"), group.items.first { $0.tag == "auto" })
        }
        return (String(format: String(localized: "Auto — %@"), auto.selected), auto.items.first { $0.tag == auto.selected })
    }

    // The current server as a button that opens the server list, as on Android
    // (Home → ServersScreen). A menu Picker here was rebuilt with every group update
    // and threw the user back to the top while scrolling through it.
    @ViewBuilder private var serverSelector: some View {
        if let group = serverGroup, !group.items.isEmpty {
            Button {
                showServers = true
            } label: {
                let label = serverLabel(group)
                HStack(spacing: 8) {
                    Text(verbatim: label.title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let item = label.delay, item.urlTestDelay > 0 {
                        Text(verbatim: "·")
                            .foregroundStyle(.secondary)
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
            .accessibilityIdentifier("vpn4tv.servers")
        }
    }

    // MARK: - connect

    private var connectSection: some View {
        VStack(spacing: 20) {
            Text(statusText)
                .font(.title2.bold())
                .foregroundStyle(statusColor)
                // VPN4TV: for the on-device tests (SFTUITests), whatever the language.
                .accessibilityIdentifier("vpn4tv.status")
                .accessibilityValue(statusKey)

            Button {
                // VPN4TV: with no subscription there is nothing to connect with:
                // onboarding instead of an error.
                if profilesLoaded, profiles.isEmpty, profile.status == .disconnected {
                    showOnboarding = true
                    return
                }
                // The press itself shows "Connecting…" and turns a second press
                // away (toggle).
                guard !isStarting else { return }
                if profile.status == .disconnected {
                    isStarting = true
                }
                Task { await toggle() }
            } label: {
                connectLabel
                    .font(.headline)
                    .frame(maxWidth: 280)
                    .padding(.vertical, 14)
            }
            // VPN4TV: Connect is the screen's main action, in the brand colour;
            // Disconnect is a plain button, not red: HIG keeps red for actions
            // that destroy data. One style with a tint, not two styles, so the
            // button keeps its identity and the TV's focus when it flips.
            .buttonStyle(.borderedProminent)
            .tint(showsDisconnect ? Color.gray : Color.vpn4tvBrand)
            .controlSize(.large)
            .disabled(!connectEnabled)
            .accessibilityIdentifier("vpn4tv.connect")
            #if os(tvOS)
            .focused($focus, equals: .connect)
            #endif

            if profile.status.isConnectedStrict {
                // VPN4TV: wider on the TV, where 360 cut a server's name to
                // "US39MO… · 960663".
                #if os(tvOS)
                    serverSelector
                        .frame(maxWidth: 720)
                #else
                    serverSelector
                        .frame(maxWidth: 360)
                #endif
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
                    // VPN4TV: the system's units (КБ, not the core's kB), as the
                    // cache and data sizes in Settings show them.
                    Label(ByteCountFormatter.string(fromByteCount: status.uplinkTotal, countStyle: .file), systemImage: "arrow.up")
                    Label(ByteCountFormatter.string(fromByteCount: status.downlinkTotal, countStyle: .file), systemImage: "arrow.down")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .onReceive(environments.commandClient.statusPublisher) { status = $0 }
        }
    }

    /// The app prepares a start or the system brings the tunnel up.
    private var isConnecting: Bool {
        isStarting || profile.isPreparing || profile.status == .connecting
    }

    private var showsDisconnect: Bool {
        !isConnecting && profile.status.isConnectedStrict
    }

    // As on Android: Connect when stopped, Disconnect when up, and neither while
    // it is on its way up or down.
    private var connectEnabled: Bool {
        if isConnecting { return false }
        switch profile.status {
        case .disconnected, .connected, .reasserting: return true
        default: return false
        }
    }

    @ViewBuilder private var connectLabel: some View {
        if isConnecting {
            HStack(spacing: 8) {
                ProgressView()
                Text("Connecting…")
            }
        } else if profile.status == .disconnecting {
            Text("Disconnecting…")
        } else if profile.status.isConnectedStrict {
            Text("Disconnect")
        } else {
            Text("Connect")
        }
    }

    private var statusText: String {
        if isConnecting { return String(localized: "Connecting") }
        switch profile.status {
        case .connected, .reasserting: return String(localized: "Connected")
        case .disconnecting: return String(localized: "Disconnecting")
        default: return String(localized: "Disconnected")
        }
    }

    private var statusKey: String {
        if isConnecting { return "connecting" }
        switch profile.status {
        case .connected, .reasserting: return "connected"
        case .disconnecting: return "disconnecting"
        default: return "disconnected"
        }
    }

    private var statusColor: Color {
        if isConnecting { return .yellow }
        switch profile.status {
        case .connected, .reasserting: return .green
        case .disconnecting: return .yellow
        default: return .secondary
        }
    }

    private func toggle() async {
        let stopping = profile.status.isConnectedStrict
        do {
            if stopping {
                try await profile.stop()
            } else if profile.status == .disconnected {
                // The self-checks' fallbacks (FakeDNS, dns-ru) are cleared by
                // ExtensionProfile.start, for every start the user asks for.
                // VPN4TV: this start reads the config as it is now.
                reloadWhenConnected = false
                try await profile.start()
                // From here the system's status drives the button; should it not
                // move at all, the button must not stay blocked.
                try? await Task.sleep(nanoseconds: 3 * NSEC_PER_SEC)
                if profile.status == .disconnected {
                    isStarting = false
                }
            }
        } catch {
            isStarting = false
            alert = AlertState(action: stopping ? "stop service" : "start service", error: error)
        }
    }

    /// Keep the DNS probe fresh while the tunnel is down, so a connect need not
    /// wait for it. Never through the tunnel: there it would measure the VPN's
    /// exit, not the network dns-direct uses.
    private func refreshDnsProbe() {
        guard profile.status == .disconnected else { return }
        Task.detached {
            await DnsProber.refreshIfStale()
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
        .accessibilityIdentifier("vpn4tv.addKey")
    }

    // MARK: - actions

    private func updateSubscription() async {
        guard let sel = selectedProfile, !isUpdating else { return }
        isUpdating = true
        defer { isUpdating = false }
        do {
            let result = try await SubscriptionUpdater.update(sel)
            await applyUpdate(result)
        } catch {
            alert = AlertState(action: "update subscription", error: error)
        }
    }

    /// VPN4TV: the selected subscription is refreshed when Home appears and
    /// when the app comes back to the foreground, once its key is older than
    /// the interval its server gives (an hour for ours), as Android refreshes
    /// it on every start. Quiet: no spinner, and a failed fetch says nothing
    /// (the stored config stays); a change reaches the tunnel as a manual
    /// update does. Overlapping updates of the profile are one update
    /// (SubscriptionUpdater).
    private func refreshSubscriptionIfStale() {
        guard let sel = selectedProfile, sel.type == .remote, sel.remoteURL?.isEmpty == false, !isUpdating else { return }
        if let lastUpdated = sel.lastUpdated, lastUpdated > Date(timeIntervalSinceNow: -sel.autoUpdateIntervalOrDefault) {
            return
        }
        Task {
            guard let result = try? await SubscriptionUpdater.update(sel) else { return }
            await applyUpdate(result)
        }
    }

    private func applyUpdate(_ result: SubscriptionUpdater.Result) async {
        if let info = result.userInfo {
            subscriptionInfo = info
        }
        // Apply a changed config to the running tunnel. reloadService hands the
        // extension fresh start options from disk; a bare serviceReload would
        // only replay the config the tunnel started with. A stopped tunnel
        // gets fresh saved start options for a start by the system.
        if result.changed {
            if isConnecting {
                reloadWhenConnected = true
            }
            // VPN4TV: a reload that failed says what runs now: the previous
            // configuration again, or nothing (the VPN went off).
            do {
                try await profile.applyProfileChange()
            } catch {
                alert = AlertState(action: "reload service", error: error)
            }
        }
        environments.profileUpdate.send()
        await reload()
    }

    private func loadSubscriptionInfo() async {
        guard let id = selectedProfile?.id else {
            subscriptionInfo = nil
            return
        }
        subscriptionInfo = await SubscriptionInfo.load(profileID: id)
    }

    private func reload() async {
        var list = (try? await ProfileManager.list()) ?? []
        // VPN4TV: tvOS may have purged the database (Library/Caches) while the
        // app was not running: the subscriptions come back from their backup,
        // and their updates are scheduled.
        if await SubscriptionBackup.sync() {
            list = (try? await ProfileManager.list()) ?? []
            await ProfileUpdateTask.scheduleAfterImport()
        }
        let selected = await SharedPreferences.selectedProfileID.get()
        await MainActor.run {
            profiles = list
            profilesLoaded = true
            // VPN4TV: kept here, where the list is read on every platform (on
            // the Mac it stayed true after onboarding).
            environments.emptyProfiles = list.isEmpty
            selectedProfileID = list.contains(where: { $0.id == selected }) ? selected : (list.first?.id ?? -1)
            if list.isEmpty, !didAutoOnboard, !showDataNotice {
                didAutoOnboard = true
                showOnboarding = true
            }
        }
        await loadSubscriptionInfo()
    }
}
