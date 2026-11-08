import Combine
import Libbox
import Library
import NetworkExtension
import SwiftUI

// VPN4TV: Android-style single-screen Home (clone of vpn4tv-native HomeScreen).
// Subscription card + server selector + big connect button + a pinned
// "Add a VPN4TV key" button, with a manual subscription-update action and
// auto-onboarding on first launch (no profiles). Shown as the Home tab's
// content; the other tabs stay reachable. One column on a phone in portrait;
// two (the key, the connection) in landscape, on the iPad and on the iPhone
// Duo's inner display, where a fold also keeps both clear of it. The data
// notice comes before all this, at app level (each MainView).
@MainActor
public struct VPN4TVHomeView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @EnvironmentObject private var environments: ExtensionEnvironments
    @EnvironmentObject private var profile: ExtensionProfile
    @StateObject private var groupModel = GroupListViewModel()

    @State private var profiles: [Profile] = []
    /// VPN4TV: the list was read once: before that, an empty list says nothing.
    @State private var profilesLoaded = false
    @State private var selectedProfileID: Int64 = -1
    @State private var showOnboarding = false
    @State private var didAutoOnboard = false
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
    #if os(iOS)
        @Environment(\.horizontalSizeClass) private var horizontalSizeClass
        @Environment(\.verticalSizeClass) private var verticalSizeClass
        /// Counts the iPhone Duo's changes of pose: Home lays itself out again
        /// around the fold at once (Fold, HingeObserver).
        @State private var hingeChanges = 0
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
        // VPN4TV: scrolls when it does not fit (large text, a small phone), and
        // still fills the screen with the spacers when it does.
        GeometryReader { proxy in
            #if os(iOS)
                foldAwareContent(proxy)
            #else
                ScrollView {
                    layout(proxy)
                }
            #endif
        }
        #if os(tvOS)
        .defaultFocus($focus, .connect)
        #else
        .modifier(UpdateKeyToolbar(isVisible: canUpdateSelected, isUpdating: isUpdating) {
            Task { await updateSubscription() }
        })
        #endif
        #if os(iOS)
        .modifier(HingeObserver(changes: $hingeChanges))
        #endif
        .alert($alert)
        .onAppear {
            environments.connect()
            groupModel.connect()
            Task {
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
        // VPN4TV: VoiceOver hears the new state after Connect or Disconnect,
        // or when the system changes it; the button under the finger only
        // changed its own text (HIG, VoiceOver › navigation: report changes).
        .onChangeCompat(of: statusText) { text in
            if scenePhase == .active {
                VPN4TVAccessibility.announce(text)
            }
        }
        .onReceive(environments.commandClient.$groups) { groups in
            groupModel.setGroups(groups)
        }
        .onReceive(environments.profileUpdate) { _ in Task { await reload() } }
        .onReceive(environments.selectedProfileUpdate) { _ in Task { await reload() } }
        // VPN4TV: platformSheet, a full screen on tvOS: since tvOS 26 a sheet is
        // a narrow card, and the onboarding's QR, code and text did not fit it.
        // VPN4TV: on tvOS the remote's Back closes these screens, and the HIG
        // wants a close button in the content, not on the top bar (modality):
        // the onboarding has its own, the lists need none. On the iPhone, the
        // iPad and the Mac the way out is a close button at the leading edge,
        // not a lone Done: nothing in these sheets waits to be confirmed (a
        // server or a key applies when tapped, a key from the bot closes the
        // sheet itself) — HIG, sheets.
        .platformSheet(isPresented: $showOnboarding, size: .init(minWidth: 520, minHeight: 500), onDismiss: { Task { await reload() } }) {
            VPN4TVOnboardingView()
                .environmentObject(environments)
            #if !os(tvOS)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        SheetCloseButton { showOnboarding = false }
                    }
                }
            #endif
        }
        .platformSheet(isPresented: $showServers, size: .init(minWidth: 420, minHeight: 480)) {
            VPN4TVServerListView(groupModel: groupModel, groupTag: serverGroup?.tag ?? "")
            #if !os(tvOS)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        SheetCloseButton { showServers = false }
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
                        SheetCloseButton { showProfiles = false }
                    }
                }
            #endif
        }
    }

    // MARK: - layouts

    /// The scrolling layouts. A fold from top to bottom keeps the two columns
    /// on its sides: scrolling up and down never carries them over it.
    @ViewBuilder
    private func layout(_ proxy: GeometryProxy) -> some View {
        #if os(iOS)
            if let fold = Fold.crossing(proxy), fold.splitsColumns {
                columnsBesideFold(fold, size: proxy.size)
            } else if usesColumns {
                columns(minHeight: proxy.size.height)
            } else {
                singleColumn(minHeight: proxy.size.height)
            }
        #else
            singleColumn(minHeight: proxy.size.height)
        #endif
    }

    /// A phone in portrait, the Mac and the TV: the key, the connection and the
    /// add button from top to bottom, at most ~420 pt wide but on the TV.
    private func singleColumn(minHeight: CGFloat) -> some View {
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
        .frame(maxWidth: .infinity, minHeight: minHeight)
    }

    #if os(iOS)
        /// VPN4TV: by size class (HIG, layout › size classes): a phone in
        /// landscape (compact height), where one column put the server and the
        /// traffic under the tab bar, and the iPad and the iPhone Duo's inner
        /// display (regular width), where it was a strip in the middle.
        private var usesColumns: Bool {
            verticalSizeClass == .compact || horizontalSizeClass == .regular
        }

        private var compactHeight: Bool {
            verticalSizeClass == .compact
        }

        /// The key (name, expiry, add a key) beside the connection (status,
        /// Connect, server, traffic); in landscape on a phone both fit the
        /// height between the bars without scrolling.
        private func columns(minHeight: CGFloat) -> some View {
            HStack(alignment: .center, spacing: compactHeight ? 32 : 48) {
                keyColumn
                    .frame(maxWidth: 420)
                    .frame(maxWidth: .infinity)
                connectSection
                    .frame(maxWidth: 420)
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, compactHeight ? 8 : 24)
            .frame(maxWidth: .infinity, minHeight: minHeight)
        }

        private var keyColumn: some View {
            VStack(spacing: compactHeight ? 12 : 20) {
                header
                addButton
            }
        }

        /// VPN4TV: the iPhone Duo partly open (HIG, designing for iPhone Duo ›
        /// reserved regions: nothing on the fold; avoid extreme layout changes
        /// as it folds, move only what must move): Home's content is read
        /// against the fold where the fold is, in the GeometryReader's own
        /// coordinates (Fold). A fold from top to bottom: the scrolling
        /// layouts, whose columns stand on its two sides (layout). A fold
        /// across the screen: the two columns, opened at the fold, without
        /// scrolling, which would carry the content over the fold; if a part
        /// does not fit its side (large text), the usual columns instead.
        @ViewBuilder
        private func foldAwareContent(_ proxy: GeometryProxy) -> some View {
            let _ = hingeChanges
            if #available(iOS 16.0, *) {
                if let fold = Fold.crossing(proxy), !fold.splitsColumns {
                    ViewThatFits(in: .vertical) {
                        columnsAroundFold(fold, size: proxy.size)
                            .frame(maxHeight: .infinity, alignment: .top)
                        ScrollView {
                            layout(proxy)
                        }
                    }
                } else {
                    ScrollView {
                        layout(proxy)
                    }
                }
            } else {
                ScrollView {
                    layout(proxy)
                }
            }
        }

        /// The fold from top to bottom: the key on one side, the connection on
        /// the other, as the two columns are when it is flat.
        private func columnsBesideFold(_ fold: Fold, size: CGSize) -> some View {
            HStack(spacing: 0) {
                keyColumn
                    .frame(maxWidth: 420)
                    .padding(.horizontal, 16)
                    .frame(width: max(fold.frame.minX, 0))
                Color.clear
                    .frame(width: fold.frame.width)
                connectSection
                    .frame(maxWidth: 420)
                    .padding(.horizontal, 16)
                    .frame(width: max(size.width - fold.frame.maxX, 0))
            }
            .frame(minHeight: size.height)
        }

        /// The fold across the screen: the same two columns as when it is flat,
        /// each opened at the fold, what stood above its middle above it and
        /// what stood below under it, each part against the fold (the key's
        /// name over the add button; the status and Connect over the server
        /// and the traffic). As high as the screen, less a point of slack,
        /// while every part fits its side; a part that does not makes it
        /// higher, and ViewThatFits takes the usual layout.
        private func columnsAroundFold(_ fold: Fold, size: CGSize) -> some View {
            let above = max(fold.frame.minY, 0)
            let gap = fold.frame.height
            let below = max(size.height - fold.frame.maxY - 1, 0)
            return HStack(alignment: .top, spacing: compactHeight ? 32 : 48) {
                foldColumn(above: above, gap: gap, below: below) {
                    header
                } lower: {
                    addButton
                }
                foldColumn(above: above, gap: gap, below: below) {
                    connectControls
                } lower: {
                    connectDetails
                }
            }
            .padding(.horizontal, 24)
        }

        private func foldColumn<Upper: View, Lower: View>(
            above: CGFloat,
            gap: CGFloat,
            below: CGFloat,
            @ViewBuilder upper: () -> Upper,
            @ViewBuilder lower: () -> Lower
        ) -> some View {
            VStack(spacing: 0) {
                upper()
                    .frame(maxWidth: 420)
                    .padding(.top, 8)
                    .frame(maxWidth: .infinity, minHeight: above, alignment: .bottom)
                Color.clear
                    .frame(height: gap)
                lower()
                    .frame(maxWidth: 420)
                    .padding(.bottom, 8)
                    .frame(maxWidth: .infinity, minHeight: below, alignment: .top)
            }
        }
    #endif

    // MARK: - header (subscription + subscriptions button)

    private var header: some View {
        VStack(spacing: 12) {
            // VPN4TV: no app name over Home (HIG: no window titled with the
            // app's name, no logo throughout the app). Update key is in the bar
            // on the iPhone, the iPad and the Mac (UpdateKeyToolbar); on the TV
            // it is a labelled button in the centre column (below): the focus
            // engine could not reach an icon at the right edge from the centred
            // controls, and it showed no text.

            // VPN4TV: the subscription's name opens the subscriptions screen,
            // where it is switched, updated, renamed or deleted (Android's
            // Home → Подписки); the picker here could only switch.
            if let sel = selectedProfile {
                Button {
                    showProfiles = true
                } label: {
                    HStack(spacing: 8) {
                        // VPN4TV: the whole name at any text size, over up to
                        // three lines, not cut in the middle (HIG, typography ›
                        // Dynamic Type: no truncation in a scrolling screen).
                        Text(verbatim: sel.name)
                            .lineLimit(3)
                            .multilineTextAlignment(.center)
                        // Forward, not right: it turns with a right-to-left
                        // language (HIG, right to left).
                        Image(systemName: "chevron.forward")
                            .font(.footnote.bold())
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .font(.headline)
                }
                .buttonStyle(.bordered)
                #if os(iOS)
                // 44 pt and more to tap (HIG, buttons), not the regular 34.
                .controlSize(.large)
                #endif
                .accessibilityHint(Text("Opens the list of keys"))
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
                let delay = label.delay.flatMap { $0.urlTestDelay > 0 ? $0 : nil }
                HStack(spacing: 8) {
                    // VPN4TV: at the accessibility text sizes the delay goes
                    // under the name, which keeps the width (HIG, typography ›
                    // Dynamic Type: a stacked layout at large sizes).
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(spacing: 2) {
                            serverName(label.title)
                            if let delay {
                                delayText(delay)
                            }
                        }
                    } else {
                        serverName(label.title)
                        if let delay {
                            Text(verbatim: "·")
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            delayText(delay)
                        }
                    }
                    Image(systemName: "chevron.forward")
                        .font(.footnote.bold())
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(.bordered)
            #if os(iOS)
            .controlSize(.large)
            #endif
            .accessibilityHint(Text("Opens the list of servers"))
            .accessibilityIdentifier("vpn4tv.servers")
        }
    }

    /// The name from its start, where the servers differ (the « · 960663»
    /// after it is the account's and the same on every server), over two
    /// lines when it must, cut at its end only past them.
    private func serverName(_ title: String) -> some View {
        Text(verbatim: title)
            .lineLimit(2)
            .truncationMode(.tail)
            .multilineTextAlignment(.center)
    }

    private func delayText(_ item: OutboundGroupItem) -> some View {
        Text(item.delayString)
            .foregroundStyle(item.delayColor)
            .monospacedDigit()
    }

    // MARK: - connect

    /// Tighter in landscape on a phone, where the column must fit between the
    /// bars.
    private var isTight: Bool {
        #if os(iOS)
            compactHeight
        #else
            false
        #endif
    }

    private var connectSpacing: CGFloat {
        isTight ? 12 : 20
    }

    private var connectSection: some View {
        VStack(spacing: connectSpacing) {
            connectControls
            connectDetails
        }
    }

    /// The status and Connect: over the iPhone Duo's fold when it runs across
    /// the screen (columnsAroundFold).
    private var connectControls: some View {
        VStack(spacing: connectSpacing) {
            Text(statusText)
                .font(.title2.bold())
                .foregroundStyle(statusColor)
                // VPN4TV: for the on-device tests (SFTUITests, SFIUITests),
                // whatever the language: the identifier, and the state's key
                // as the value only under the tests, as VoiceOver reads a value
                // after the text («Подключено, connected»).
                .accessibilityIdentifier("vpn4tv.status")
                .modifier(StatusKeyForTests(key: statusKey))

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
                    .padding(.vertical, isTight ? 8 : 14)
                #if os(iOS)
                    // Disconnect: the text colour on the light gray; Connect
                    // keeps the style's own white on the purple.
                    .foregroundStyle(showsDisconnect ? AnyShapeStyle(Color.primary) : AnyShapeStyle(HierarchicalShapeStyle.primary))
                #endif
            }
            // VPN4TV: Connect is the screen's main action, in the brand colour;
            // Disconnect is a plain button, not red: HIG keeps red for actions
            // that destroy data. One style with a tint, not two styles, so the
            // button keeps its identity and the TV's focus when it flips. On the
            // iPhone and the iPad Disconnect is the system's fifth gray under
            // the text colour (16.7:1 light, 13.9:1 dark): white on the middle
            // gray read 3.3:1, under the 4.5:1 its 17 pt text needs. The Mac's
            // prominent style draws its label white whatever the label asks
            // (white on a light gray there): Disconnect is the bordered style,
            // the system's light gray under the text colour (13.0:1 light,
            // 9.9:1 dark, measured on a rendering on macOS 26).
            #if os(macOS)
            .modifier(MacConnectButtonStyle(disconnect: showsDisconnect))
            #else
            .buttonStyle(.borderedProminent)
            .tint(showsDisconnect ? Self.disconnectTint : Color.vpn4tvBrand)
            #endif
            .controlSize(.large)
            .disabled(!connectEnabled)
            .accessibilityIdentifier("vpn4tv.connect")
            #if os(tvOS)
            .focused($focus, equals: .connect)
            #endif
        }
    }

    /// The server and the traffic while connected: under the iPhone Duo's
    /// fold when it runs across the screen (columnsAroundFold).
    @ViewBuilder private var connectDetails: some View {
        if profile.status.isConnectedStrict {
            VStack(spacing: connectSpacing) {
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
                    // cache and data sizes in Settings show them. The arrows say
                    // the direction only to the eye: VoiceOver gets it in words.
                    let sent = ByteCountFormatter.string(fromByteCount: status.uplinkTotal, countStyle: .file)
                    let received = ByteCountFormatter.string(fromByteCount: status.downlinkTotal, countStyle: .file)
                    Label(sent, systemImage: "arrow.up")
                        .accessibilityLabel(Text(String(format: String(localized: "Sent %@"), sent)))
                    Label(received, systemImage: "arrow.down")
                        .accessibilityLabel(Text(String(format: String(localized: "Received %@"), received)))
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

    /// VPN4TV: the app's own green and yellow, readable in the light
    /// appearance too (the system's read 2.0:1 and 1.35:1 there).
    private var statusColor: Color {
        if isConnecting { return .vpn4tvCaution }
        switch profile.status {
        case .connected, .reasserting: return .vpn4tvSuccess
        case .disconnecting: return .vpn4tvCaution
        default: return .secondary
        }
    }

    #if !os(macOS)
        private static var disconnectTint: Color {
            #if os(iOS)
                Color.vpn4tvDisconnectFill
            #else
                Color.gray
            #endif
        }
    #endif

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
            // VPN4TV: wraps at large text sizes instead of shrinking and then
            // cutting the text (HIG, typography › Dynamic Type).
            Label("Add key via Telegram →", systemImage: "paperplane.fill")
                .font(.headline)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        // The arrow is for the eye; VoiceOver would read it out.
        .accessibilityLabel(Text("Add key via Telegram"))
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
            // VPN4TV: the spinner in the bar just stops; VoiceOver says so.
            VPN4TVAccessibility.announce(String(localized: "Key updated"))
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
            if list.isEmpty, !didAutoOnboard {
                didAutoOnboard = true
                showOnboarding = true
            }
        }
        await loadSubscriptionInfo()
    }
}

/// VPN4TV: the home screen's status as a language-independent key for the UI
/// tests (VPN4TVTestSupport, VPN4TVPhoneTour read it as the value), set only
/// when the app runs under them: VoiceOver reads a value after the text.
private struct StatusKeyForTests: ViewModifier {
    let key: String

    func body(content: Content) -> some View {
        if VPN4TVAccessibility.underUITests {
            content.accessibilityValue(Text(verbatim: key))
        } else {
            content
        }
    }
}

#if os(macOS)
    /// VPN4TV: the Mac's Connect and Disconnect (VPN4TVHomeView.connectSection):
    /// Connect prominent in the brand purple; Disconnect the plain bordered
    /// style without a tint, the bordered style's tint colours its label.
    private struct MacConnectButtonStyle: ViewModifier {
        let disconnect: Bool

        func body(content: Content) -> some View {
            if disconnect {
                content.buttonStyle(.bordered)
            } else {
                content
                    .buttonStyle(.borderedProminent)
                    .tint(Color.vpn4tvBrand)
            }
        }
    }
#endif

#if !os(tvOS)
    /// VPN4TV: Update key in the navigation bar (the iPhone, the iPad) or the
    /// window's toolbar (the Mac), only while there is a key to update: a
    /// titled symbol at the bar's own size (44 pt and more, not a bare 17 pt
    /// icon), and on the iPhone Duo's vertical bar it keeps its title.
    private struct UpdateKeyToolbar: ViewModifier {
        let isVisible: Bool
        let isUpdating: Bool
        let action: () -> Void

        func body(content: Content) -> some View {
            // A conditional item needs iOS 16; iOS 15 hides the button inside
            // an item that stays.
            if #available(iOS 16.0, macOS 13.0, *) {
                content.toolbar {
                    if isVisible {
                        ToolbarItem(placement: .primaryAction) {
                            button
                        }
                    }
                }
            } else {
                content.toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        if isVisible {
                            button
                        }
                    }
                }
            }
        }

        private var button: some View {
            Button(action: action) {
                if isUpdating {
                    ProgressView()
                } else {
                    Label("Update key", systemImage: "arrow.clockwise")
                }
            }
            .disabled(isUpdating)
            .help("Update key")
            .accessibilityLabel(Text("Update key"))
        }
    }
#endif

#if os(iOS)
    /// VPN4TV: counts the iPhone Duo's changes of pose (the hinge's status:
    /// closed, partly open, open; iOS 27.1), so Home reads the fold again as
    /// the device folds or opens; the angle alone moves nothing.
    private struct HingeObserver: ViewModifier {
        @Binding var changes: Int

        func body(content: Content) -> some View {
            if #available(iOS 27.1, *) {
                content.onHingeChange { old, new in
                    if old.hinge?.status != new.hinge?.status {
                        changes &+= 1
                    }
                }
            } else {
                content
            }
        }
    }

    /// VPN4TV: the fold of a partly open iPhone Duo where it crosses Home: the
    /// active division reserved region (iOS 27.1). Its frame is in the
    /// coordinates of the GeometryReader that asks (ReservedRegion.frame: "in
    /// the view's coordinate space, including the margins"), the reader's top
    /// leading corner at zero, mirrored for right-to-left as the stacks that
    /// use it; the margins for interactive content are already in it. Nil on
    /// every other device, pose and system.
    private struct Fold {
        /// What content keeps clear of; at least `minimumGap` across.
        let frame: CGRect

        private static let minimumGap: CGFloat = 24

        /// The fold runs from top to bottom: the two parts side by side.
        var splitsColumns: Bool {
            frame.height >= frame.width
        }

        static func crossing(_ proxy: GeometryProxy) -> Fold? {
            guard #available(iOS 27.1, *) else { return nil }
            let bounds = CGRect(origin: .zero, size: proxy.size)
            for region in proxy.reservedRegions(kind: .division) where region.isActive {
                let line = region.frame
                var area = line
                if line.height >= line.width {
                    area = area.insetBy(dx: min(0, (area.width - minimumGap) / 2), dy: 0)
                } else {
                    area = area.insetBy(dx: 0, dy: min(0, (area.height - minimumGap) / 2))
                }
                let crossing = area.intersection(bounds)
                if !crossing.isNull, crossing.width > 0, crossing.height > 0 {
                    return Fold(frame: crossing)
                }
            }
            return nil
        }
    }
#endif
