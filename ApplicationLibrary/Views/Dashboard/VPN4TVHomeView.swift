import Combine
import Libbox
import Library
import NetworkExtension
import SwiftUI
#if os(iOS)
    import UIKit
#endif

// VPN4TV: Android-style single-screen Home (clone of vpn4tv-native HomeScreen).
// Subscription card + server selector + big connect button + a pinned
// "Add a VPN4TV key" button, with a manual subscription-update action and
// auto-onboarding on first launch (no profiles). Shown as the Home tab's
// content; the other tabs stay reachable. One column on a phone in portrait;
// two (the key, the connection) in landscape, on the iPad and on the iPhone
// Duo's inner display, where a fold also keeps both clear of it. The data
// notice comes before all this, at app level (each MainView). On the iPhone
// and the iPad Home also stands before the VPN configuration exists
// (ExtensionProfile.unconfigured): keys are added as usual, and the first
// Connect asks for the VPN permission (VPN4TVAllowVPNView in a sheet). In
// regular width and height (the iPad, the iPhone Duo's inner display, a wide
// window) the server list with its latency stands beside Home, and the keys
// open under the key's name, not in sheets (ServersBesideHome).
@MainActor
public struct VPN4TVHomeView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @EnvironmentObject private var environments: ExtensionEnvironments
    @EnvironmentObject private var profile: ExtensionProfile
    /// VPN4TV: App Store purchases (the add button's wording, the listener).
    @ObservedObject private var billing = StoreBilling.shared
    /// VPN4TV: this window's router (MainView's), else the shared one.
    @Environment(\.vpn4tvHomeRouter) private var windowRouter
    @StateObject private var groupModel = GroupListViewModel()

    @State private var profiles: [Profile] = []
    /// VPN4TV: the list was read once: before that, an empty list says nothing.
    @State private var profilesLoaded = false
    @State private var selectedProfileID: Int64 = -1
    @State private var showOnboarding = false
    @State private var didAutoOnboard = false
    /// VPN4TV: the keys that had come when the add-key screen was asked for:
    /// it closes for the next one, also for one that came before its first
    /// frame (KeyArrivals).
    @State private var keysBeforeOnboarding = 0
    /// VPN4TV: a key on its way by a link or from another app.
    @ObservedObject private var arrivals = KeyArrivals.shared
    @State private var isUpdating = false
    @State private var showServers = false
    @State private var showProfiles = false
    @State private var alert: AlertState?
    /// Connect was pressed and the system has not reported the start yet: the
    /// options take a few seconds to prepare before the status moves.
    @State private var isStarting = false
    /// VPN4TV: when Connect was pressed: a double click is not a Cancel.
    @State private var pressedAt = Date.distantPast
    /// VPN4TV: why the connection ended by itself, until the next Connect.
    @State private var ended: EndNotice.Why?
    /// VPN4TV: what else keeps the VPN from working (HomeNotice), and the other
    /// VPNs the person has been told about.
    @State private var notice: HomeNotice?
    @State private var closedNotices: Set<String> = []
    /// VPN4TV: expiry and traffic of the selected subscription, as kept by the
    /// last update: Home owns it, so an update, a profile change or a connect
    /// shows the new state at once.
    @State private var subscriptionInfo: SubscriptionUserInfo?
    /// VPN4TV: a changed config came while a start was on its way, which may
    /// have read the old one: the tunnel reloads once it is up.
    @State private var reloadWhenConnected = false
    /// VPN4TV: the menu bar's Test latency, until a server list starts it
    /// (VPN4TVServerListView: beside Home, or in the sheet it opens).
    @State private var latencyTestRequested = false
    /// VPN4TV: the keys listed under the key's name (the servers beside Home).
    @State private var keysExpanded = false
    /// VPN4TV: a Top Shelf card's connect to its server, under way
    /// (connectToServer): another card replaces it.
    @State private var serverSwitch: Task<Void, Never>?
    #if os(iOS)
        /// VPN4TV: Connect on this screen started the tunnel and the system
        /// has not reported it up yet: when it does, the connect counts for
        /// the Siri tip and goes to the system as a suggestion
        /// (VPN4TVIntentDonations); a start that falls back to disconnected
        /// counts for nothing.
        @State private var manualStartPending = false
        /// VPN4TV: the VPN permission screen (VPN4TVAllowVPNView), from the
        /// first Connect while the VPN configuration does not exist yet
        /// (DashboardView shows Home without it on the iPhone and the iPad).
        @State private var showAllowVPN = false
        /// VPN4TV: the outcome of Connect, felt (VPN4TVHaptics).
        @State private var haptic = VPN4TVHapticTrigger()
        /// VPN4TV: grows when the App Store rating request is due
        /// (VPN4TVReviewRequest, ReviewRequestModifier).
        @State private var reviewRequests = 0
        /// VPN4TV: a key dropped on Home (the iPad) is being added.
        @State private var addingDroppedKey = false
        /// VPN4TV: Rename and the paste screen of the keys under the key's
        /// name, pushed by Home (VPN4TVProfilesView.InlineActions).
        @State private var renamingKey: Profile?
        @State private var pastingKey = false
        @State private var pasteKeyText = ""
    #endif
    #if os(tvOS)
        /// VPN4TV: Connect takes the focus when Home opens, as Android's
        /// connectFocus.requestFocus().
        private enum HomeFocus: Hashable {
            case connect
        }

        @FocusState private var focus: HomeFocus?
    #endif
    #if os(macOS)
        /// The page chosen in the sidebar.
        @Environment(\.selection) private var selection
    #endif
    #if os(iOS)
        @Environment(\.horizontalSizeClass) private var horizontalSizeClass
        @Environment(\.verticalSizeClass) private var verticalSizeClass
        /// Counts the iPhone Duo's changes of pose: Home lays itself out again
        /// around the fold at once (Fold, HingeObserver).
        @State private var hingeChanges = 0
    #endif

    public init() {}

    private var router: VPN4TVHomeRouter {
        windowRouter ?? .shared
    }

    private var selectedProfile: Profile? {
        profiles.first { $0.id == selectedProfileID } ?? profiles.first
    }

    /// VPN4TV: the iPad, the iPhone Duo's inner display, a wide window
    /// (regular width and height; HIG, designing for iPadOS and for iPhone
    /// Duo: another level of the hierarchy on the larger display, fewer modal
    /// views): the server list with its latency beside Home, the keys under
    /// the key's name. A phone keeps its sheets, in landscape too (compact
    /// height: the two columns of Home).
    private var listsServersBeside: Bool {
        #if os(iOS)
            horizontalSizeClass == .regular && verticalSizeClass == .regular
        #else
            false
        #endif
    }

    /// The server list is on screen beside Home: no sheet for the servers or
    /// the keys. ArrangementView's split shows both views in regular width
    /// (it shows the primary alone only on the closed iPhone Duo, which is
    /// compact).
    private var serversBeside: Bool {
        listsServersBeside
    }

    /// What the iPad's menu bar may ask of this Home (VPN4TVHomeRouter.state).
    private var routerState: VPN4TVHomeState {
        var state = VPN4TVHomeState()
        state.canUpdateKey = canUpdateSelected && !isUpdating
        state.serversBeside = serversBeside
        return state
    }

    // The user-facing outbound group to switch servers with (the "select"
    // selector, else the first selectable group).
    private var serverGroup: OutboundGroup? {
        groupModel.groups.first { $0.type == "selector" && $0.selectable }
            ?? groupModel.groups.first { $0.selectable }
    }

    public var body: some View {
        homeContent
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
            // «Download the key now»: the key server's generation, asked for while the app runs.
            GenerationPoller.start()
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
                lookForNotice()
                refreshSubscriptionIfStale()
            }
            refreshDnsProbe()
            // VPN4TV: the App Store's news of this account's subscription to
            // the head, and its key back on a new device (StoreBilling).
            billing.start(environments: environments)
        }
        .onChangeCompat(of: scenePhase) { phase in
            if phase == .active {
                environments.connect()
                refreshDnsProbe()
                Task { await lookForEnd() }
                Task {
                    await reload()
                    lookForNotice()
                    refreshSubscriptionIfStale()
                }
            }
        }
        .onChangeCompat(of: profile.status) { status in
            lookForNotice()
            // The system's status takes over from the pressed button.
            if status != .disconnected {
                isStarting = false
                if status != .disconnecting { ended = nil }
            } else {
                Task { await lookForEnd() }
                // VPN4TV: a latency test asked for and not started has no
                // servers to test now.
                latencyTestRequested = false
            }
            // environments.connect() does nothing while the tunnel is down, so the
            // one from onAppear is lost when the user connects from this screen; the
            // servers then came only when something else reconnected the client.
            if status.isConnected {
                environments.connect()
            }
            #if os(iOS)
                if status == .connected, manualStartPending {
                    manualStartPending = false
                    manualConnectSucceeded()
                } else if status == .disconnected {
                    // VPN4TV: a start from Connect that fell back to
                    // disconnected did not connect (VPN4TVHaptics).
                    if manualStartPending {
                        haptic.play(.error)
                    }
                    manualStartPending = false
                }
            #endif
            // VPN4TV: a start may have refreshed an expired key first.
            if status == .connected {
                EndNotice.allow()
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
        .onReceive(environments.profileUpdate) { _ in Task { await reload(); lookForNotice() } }
        .onReceive(environments.selectedProfileUpdate) { _ in Task { await reload(); lookForNotice() } }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemClockDidChange).receive(on: DispatchQueue.main)) { _ in lookForNotice() }
        #if os(macOS)
        // VPN4TV: another VPN comes and goes without a word to this app.
        .onReceive(Timer.publish(every: 20, on: .main, in: .common).autoconnect()) { _ in
            if scenePhase == .active { lookForNotice() }
        }
        #endif
        // VPN4TV: Servers or Add Key from the icon's quick actions or a
        // widget, also when they launched the app: a moment after Home shows,
        // as a sheet asked for while the window comes up may not appear. The
        // menu bar's commands come the same way.
        .onReceive(router.$request) { request in
            guard request != nil else { return }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 300 * NSEC_PER_MSEC)
                openRequestedSheet()
            }
        }
        // VPN4TV: what the menu bar's commands may ask of Home now.
        .onAppear {
            router.state = routerState
        }
        .onChangeCompat(of: routerState) { state in
            router.state = state
        }
        // VPN4TV: the window grew to regular width (the iPad's window, the
        // iPhone Duo opened): the list beside Home replaces its sheet, and the
        // keys' sheet becomes the list under the key's name.
        .onChangeCompat(of: serversBeside) { beside in
            guard beside else { return }
            if showServers {
                showServers = false
            }
            // The empty list's sheet (Add Key, Paste) stays: nothing would
            // stand under a key's name.
            if showProfiles, selectedProfile != nil {
                showProfiles = false
                keysExpanded = true
            }
        }
        // VPN4TV: platformSheet, a full screen on tvOS: since tvOS 26 a sheet is
        // a narrow card, and the onboarding's QR, code and text did not fit it.
        // VPN4TV: on tvOS the remote's Back closes these screens, and the HIG
        // wants a close button in the content, not on the top bar (modality):
        // the onboarding has its own, the lists need none. On the iPhone, the
        // iPad and the Mac the way out is a close button at the leading edge,
        // not a lone Done: nothing in these sheets waits to be confirmed (a
        // server or a key applies when tapped, a key from the bot closes the
        // sheet itself) — HIG, sheets.
        .platformSheet(isPresented: $showOnboarding, size: VPN4TVOnboardingView.sheetSize, onDismiss: { Task { await reload() } }) { [keysBeforeOnboarding] in
            VPN4TVOnboardingView(keysBefore: keysBeforeOnboarding)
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
            // VPN4TV: the menu bar's Test latency opens it to start the test.
            VPN4TVServerListView(groupModel: groupModel, groupTag: serverGroup?.tag ?? "", latencyTestRequested: $latencyTestRequested)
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
        #if os(iOS)
        // VPN4TV: the first Connect without the VPN configuration: the
        // permission screen that was the first screen, its Continue the
        // system's question; once allowed, the connect goes on (vpnAllowed).
        // Closing it leaves Home as it was.
        .platformSheet(isPresented: $showAllowVPN) {
            VPN4TVAllowVPNView {
                await vpnAllowed()
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    SheetCloseButton { showAllowVPN = false }
                }
            }
        }
        .vpn4tvHaptics(haptic)
        .modifier(ReviewRequestModifier(trigger: reviewRequests))
        // VPN4TV: on the iPad Home takes a key dropped from the app beside it
        // (Telegram, Notes, Safari) as the key list does (VPN4TVKeyImport).
        .vpn4tvKeyDrop(isAvailable: UIDevice.current.userInterfaceIdiom == .pad, isBusy: addingDroppedKey) { key, name in
            addDroppedKey(key, name: name)
        }
        .vpn4tvAddingKey(addingDroppedKey || arrivals.underWay > 0)
        // VPN4TV: the keys under the key's name rename a key and paste one in
        // Home's navigation, Back returns to Home (the sheet pushes them in its
        // own); here, not in the list, so they stay while Home lays itself
        // out again (a rotation, a fold).
        .pushDestination(item: $renamingKey) { key in
            RenameProfileView(name: key.name) { name in
                await renameKey(key, to: name)
            }
        }
        .pushDestination(isPresented: $pastingKey) {
            PasteImportView(text: pasteKeyText, onImported: { pastingKey = false })
                .environmentObject(environments)
        }
        #endif
    }

    // MARK: - layouts

    /// VPN4TV: Home alone, or with the server list beside it (regular width
    /// and height). The sheets, alerts and the rest of Home hang on the body
    /// around either, so they stay as they are when the window changes size.
    @ViewBuilder
    private var homeContent: some View {
        #if os(iOS)
            if listsServersBeside {
                ServersBesideHome {
                    homeColumn
                } servers: {
                    serverPane
                }
            } else {
                homeColumn
            }
        #else
            homeColumn
        #endif
    }

    /// Home's own content: it scrolls when it does not fit (large text, a
    /// small phone), and still fills the screen with the spacers when it does.
    private var homeColumn: some View {
        GeometryReader { proxy in
            #if os(iOS)
                foldAwareContent(proxy)
            #else
                ScrollView {
                    layout(proxy)
                }
            #endif
        }
    }

    /// The scrolling layouts. A fold from top to bottom keeps the two columns
    /// on its sides: scrolling up and down never carries them over it. A fold
    /// that only grazes an edge (beside the server list) is kept clear of
    /// (foldAwareContent), the layout being the usual one.
    @ViewBuilder
    private func layout(_ proxy: GeometryProxy) -> some View {
        #if os(iOS)
            let fold = Fold.crossing(proxy)
            let minHeight = proxy.size.height - (fold?.edgeInsets.top ?? 0) - (fold?.edgeInsets.bottom ?? 0)
            if let fold, fold.dividesContent, fold.splitsColumns {
                columnsBesideFold(fold, size: proxy.size)
            } else if usesColumns(in: proxy.size) {
                columns(minHeight: minHeight)
            } else {
                singleColumn(minHeight: minHeight)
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
        /// display (regular width), where it was a strip in the middle. Beside
        /// the server list Home is a pane: two columns when the pane is wider
        /// than tall (the list under it), one when it is narrow (the list
        /// beside it).
        private func usesColumns(in size: CGSize) -> Bool {
            if listsServersBeside {
                return size.width > size.height && size.width >= 600
            }
            return verticalSizeClass == .compact || horizontalSizeClass == .regular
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
        /// does not fit its side (large text), the usual columns instead. A
        /// fold at an edge of Home (the server list's pane ends at it): the
        /// usual layout, kept clear of it.
        @ViewBuilder
        private func foldAwareContent(_ proxy: GeometryProxy) -> some View {
            let _ = hingeChanges
            let fold = Fold.crossing(proxy)
            if #available(iOS 16.0, *) {
                if let fold, fold.dividesContent, !fold.splitsColumns {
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
                    .padding(fold?.edgeInsets ?? EdgeInsets())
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
        /// higher, and ViewThatFits takes the usual layout. In a narrow pane
        /// beside the server list, one column opened the same way: the key,
        /// the status and Connect above, the server, the traffic and the add
        /// button under it.
        @ViewBuilder
        private func columnsAroundFold(_ fold: Fold, size: CGSize) -> some View {
            let above = max(fold.frame.minY, 0)
            let gap = fold.frame.height
            let below = max(size.height - fold.frame.maxY - 1, 0)
            if listsServersBeside, !usesColumns(in: size) {
                foldColumn(above: above, gap: gap, below: below) {
                    VStack(spacing: connectSpacing) {
                        header
                        connectControls
                    }
                } lower: {
                    VStack(spacing: connectSpacing) {
                        connectDetails
                        addButton
                    }
                }
                .padding(.horizontal, 24)
            } else {
                HStack(alignment: .top, spacing: compactHeight ? 32 : 48) {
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

        /// VPN4TV: the server list beside Home: the one of the sheet, Home's
        /// bar holding its search, order and latency test; while the VPN is
        /// off, what brings it (the list comes from the running core, as the
        /// sheet's).
        private var serverPane: some View {
            ZStack {
                if profile.status.isConnectedStrict, let group = serverGroup, !group.items.isEmpty {
                    VPN4TVServerListView(groupModel: groupModel, groupTag: group.tag, isEmbedded: true, latencyTestRequested: $latencyTestRequested)
                } else {
                    VPN4TVEmptyState("Servers", systemImage: "server.rack", description: "Connect the VPN to choose a server and see its latency.") {
                        EmptyView()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            // Home → Подписки); the picker here could only switch. With the
            // servers beside Home the keys open under it instead, and close
            // again (a chevron down, up when open).
            if let sel = selectedProfile {
                Button {
                    if keysOpenInline {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            keysExpanded.toggle()
                        }
                    } else {
                        showProfiles = true
                    }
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
                        Image(systemName: keysOpenInline ? (keysExpanded ? "chevron.up" : "chevron.down") : "chevron.forward")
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
                .accessibilityHint(keysOpenInline && keysExpanded ? Text("Hides the list of keys") : Text("Opens the list of keys"))
                .accessibilityIdentifier("vpn4tv.keys")
            } else if profilesLoaded {
                // VPN4TV: as Android's "Подписка не настроена"; Connect opens
                // onboarding then.
                Text("No Key Added")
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
                            Text("Update Key")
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

            // VPN4TV: the keys under the key's name and its expiry, with the
            // servers beside Home: a tap on another selects it, its actions
            // button updates, renames or deletes it, Paste adds one.
            #if os(iOS)
                if selectedProfile != nil, keysOpenInline, keysExpanded {
                    VPN4TVProfilesView(inline: inlineKeyActions)
                        .environmentObject(environments)
                        .frame(maxWidth: 420)
                        .transition(.opacity)
                }
            #endif
        }
    }

    private var canUpdateSelected: Bool {
        selectedProfile?.remoteURL?.isEmpty == false
    }

    /// VPN4TV: the keys open under the key's name, not in a sheet: the
    /// servers stand beside Home.
    private var keysOpenInline: Bool {
        serversBeside
    }

    #if os(iOS)
        /// The keys under the key's name push Rename and the paste screen
        /// here, in Home's navigation.
        private var inlineKeyActions: VPN4TVProfilesView.InlineActions {
            VPN4TVProfilesView.InlineActions { key in
                renamingKey = key
            } paste: { text in
                pasteKeyText = text
                pastingKey = true
            }
        }

        /// A key renamed from the keys under the key's name, as the sheet
        /// renames one; what failed is said on Home.
        private func renameKey(_ key: Profile, to name: String) async {
            do {
                try await ProfileRemover.rename(key, to: name)
                environments.profileUpdate.send()
            } catch {
                alert = AlertState(action: "rename profile", error: error)
            }
        }
    #endif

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
    // VPN4TV: with the list beside Home, the server in use as text: the list
    // is chosen from there.
    @ViewBuilder private var serverSelector: some View {
        if let group = serverGroup, !group.items.isEmpty {
            if serversBeside {
                serverLabelContent(group, opens: false)
                    .font(.headline)
                    .padding(.vertical, 8)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("vpn4tv.servers")
            } else {
                Button {
                    #if os(macOS)
                        // VPN4TV: a page of the sidebar there, no sheet over
                        // the window for what stands beside it.
                        selection.wrappedValue = .groups
                    #else
                        showServers = true
                    #endif
                } label: {
                    serverLabelContent(group, opens: true)
                }
                .buttonStyle(.bordered)
                #if os(iOS)
                .controlSize(.large)
                #endif
                .accessibilityHint(Text("Opens the list of servers"))
                .accessibilityIdentifier("vpn4tv.servers")
            }
        }
    }

    /// The server's name and delay; with the chevron when it opens the list.
    private func serverLabelContent(_ group: OutboundGroup, opens: Bool) -> some View {
        let label = serverLabel(group)
        let delay = label.delay.flatMap { $0.urlTestDelay > 0 ? $0 : nil }
        return HStack(spacing: 8) {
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
            if opens {
                Image(systemName: "chevron.forward")
                    .font(.footnote.bold())
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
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

    /// VPN4TV: it went off and nobody disconnected (EndNotice): until the next Connect.
    private func endedNotice(_ why: EndNotice.Why) -> some View {
        VStack(spacing: 4) {
            Label {
                Text(verbatim: EndNotice.title)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.vpn4tvCaution)
            }
            .font(.headline)
            Text(verbatim: EndNotice.text(why))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("vpn4tv.ended")
    }

    private func lookForNotice() {
        #if DEBUG
            if Variant.screenshotMode { return }
        #endif
        let connected = profile.status.isConnectedStrict, key = selectedProfile?.id, closed = closedNotices
        Task {
            // Another VPN that is being turned on needs a moment to lay its
            // routes, and so does ours.
            try? await Task.sleep(nanoseconds: 1500 * NSEC_PER_MSEC)
            let found = await BlockingIO.run { HomeNotice.find(connected: connected, profileID: key, closed: closed) }
            if connected == profile.status.isConnectedStrict, key == selectedProfile?.id { notice = found }
        }
    }

    private func closeNotice(_ notice: HomeNotice) {
        switch notice {
        case let .otherVPN(names): closedNotices.insert(names)
        case let .serverLeftOut(key): LeftOutServers.told(profileID: key)
        case .wrongDate: break
        }
        self.notice = nil
        lookForNotice()
    }

    /// Why the connection is down, if it ended by itself. The extension's note comes with the stop, and a restart takes a moment.
    private func lookForEnd() async {
        try? await Task.sleep(nanoseconds: 2 * NSEC_PER_SEC)
        guard profile.status == .disconnected, !isConnecting else { return }
        if let why = EndNotice.pending() {
            ended = why
        } else if ended == nil, await profile.endedByItself() {
            ended = .system
            // The Mac's system extension cannot tell it itself.
            await EndNotice.tell(.system)
        }
    }

    /// The status and Connect: over the iPhone Duo's fold when it runs across
    /// the screen (columnsAroundFold).
    private var connectControls: some View {
        VStack(spacing: connectSpacing) {
            if let ended, profile.status == .disconnected, !isConnecting {
                endedNotice(ended)
            } else if let notice {
                HomeNoticeView(notice: notice) { closeNotice(notice) }
            }
            HStack(spacing: 10) {
                if isConnecting {
                    // Beside the words, not in the button, which is Cancel now:
                    // there it made the button taller and, on the iPhone, had
                    // the button's own colour.
                    ProgressView()
                        .accessibilityHidden(true)
                    #if os(macOS)
                        .controlSize(.small)
                    #endif
                }
                Text(statusText)
                    .font(.title2.bold())
                    .foregroundStyle(statusColor)
                    // VPN4TV: for the on-device tests (SFTUITests, SFIUITests),
                    // whatever the language: the identifier, and the state's key
                    // as the value only under the tests, as VoiceOver reads a value
                    // after the text («Подключено, connected»).
                    .accessibilityIdentifier("vpn4tv.status")
                    .modifier(StatusKeyForTests(key: statusKey))
            }

            Button {
                pressConnect()
            } label: {
                connectLabel
                    .font(.headline)
                    .frame(maxWidth: 280)
                    .padding(.vertical, isTight ? 8 : 14)
                #if os(iOS)
                    // Disconnect: the text colour on the light gray; Connect
                    // keeps the style's own white on the purple.
                    .foregroundStyle(showsStop ? AnyShapeStyle(Color.primary) : AnyShapeStyle(HierarchicalShapeStyle.primary))
                #endif
            }
            // VPN4TV: Connect is the screen's main action, in the brand colour;
            // Disconnect is a plain button, not red: HIG keeps red for actions
            // that destroy data. One style with a tint, not two styles, so the
            // button keeps its identity when it flips: the TV's focus, the
            // Mac's keyboard focus and VoiceOver cursor stay on it. On the
            // iPhone and the iPad Disconnect is the system's fifth gray under
            // the text colour (16.7:1 light, 13.9:1 dark): white on the middle
            // gray read 3.3:1, under the 4.5:1 its 17 pt text needs. The Mac's
            // prominent style draws its label white whatever the label asks:
            // there Disconnect is a gray dark enough for white (5.1:1 light and
            // dark, measured on a rendering on macOS 26).
            .buttonStyle(.borderedProminent)
            .tint(showsStop ? Self.disconnectTint : Color.vpn4tvBrand)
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
                #if os(iOS)
                    SiriStartTip()
                        .frame(maxWidth: 420)
                #endif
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

    /// The plain button, not the brand's: Disconnect, and Cancel while it connects.
    private var showsStop: Bool { showsDisconnect || isConnecting }

    // Connect when stopped, Disconnect when up, Cancel on its way up (with a bad
    // network that takes most of a minute), and nothing on its way down.
    private var connectEnabled: Bool {
        if isConnecting { return true }
        switch profile.status {
        case .disconnected, .connected, .reasserting: return true
        default: return false
        }
    }

    @ViewBuilder private var connectLabel: some View {
        if isConnecting {
            Text("Cancel")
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

    private static var disconnectTint: Color {
        #if os(tvOS)
            Color.gray
        #else
            Color.vpn4tvDisconnectFill
        #endif
    }

    /// Connect or Disconnect, pressed on Home, asked for by the icon's Connect
    /// or by the log's (VPN4TVHomeRouter.Request.connect).
    private func pressConnect() {
        // The second click of a double one is neither Cancel nor Disconnect.
        guard Date().timeIntervalSince(pressedAt) > 0.8 else { return }
        if isConnecting {
            cancelStart()
            return
        }
        pressedAt = Date()
        #if os(iOS)
            // VPN4TV: nil while the VPN configuration does not exist yet.
            let target = environments.extensionProfile
        #else
            let target: ExtensionProfile? = profile
        #endif
        // VPN4TV: with no subscription there is nothing to connect with:
        // onboarding instead of an error.
        if profilesLoaded, profiles.isEmpty, (target?.status ?? .disconnected) == .disconnected {
            openOnboarding()
            return
        }
        guard let target else {
            #if os(iOS)
                // VPN4TV: the VPN permission at the first Connect, not at
                // launch (HIG, privacy: ask when people first use what needs
                // it): its screen, then the system's question.
                showAllowVPN = true
            #endif
            return
        }
        // The press itself shows "Connecting…" and turns a second press
        // away (toggle).
        guard !isStarting else { return }
        if target.status == .disconnected {
            isStarting = true
        }
        Task { await toggle(target) }
    }

    #if os(iOS)
        /// VPN4TV: the permission screen added the VPN configuration: Home
        /// gets it (ExtensionEnvironments.reload), the screen closes, and the
        /// Connect that asked for it goes on. From the configuration itself,
        /// not `profile`: this runs in the closure the screen was built with,
        /// before the configuration existed.
        private func vpnAllowed() async {
            await environments.reload()
            showAllowVPN = false
            guard let configured = environments.extensionProfile, configured.status == .disconnected, !isStarting else {
                return
            }
            isStarting = true
            await toggle(configured)
        }
    #endif

    /// Connect was pressed and is not wanted any more.
    private func cancelStart() {
        isStarting = false
        #if os(iOS)
            manualStartPending = false
        #endif
        Task {
            do {
                try await profile.cancelStart()
            } catch {
                alert = AlertState(action: "stop service", error: error)
            }
        }
    }

    private func toggle(_ target: ExtensionProfile) async {
        let stopping = target.status.isConnectedStrict
        do {
            if stopping {
                try await target.stop()
                #if os(iOS)
                    if #available(iOS 17.0, *) {
                        VPN4TVIntentDonations.disconnected()
                    }
                #endif
            } else if target.status == .disconnected {
                // The self-checks' fallbacks (FakeDNS, dns-ru) are cleared by
                // ExtensionProfile.start, for every start the user asks for.
                // VPN4TV: this start reads the config as it is now.
                reloadWhenConnected = false
                #if os(iOS)
                    manualStartPending = true
                #endif
                ended = nil
                EndNotice.forget()
                try await target.start()
                // From here the system's status drives the button; should it not
                // move at all, the button must not stay blocked.
                try? await Task.sleep(nanoseconds: 3 * NSEC_PER_SEC)
                if target.status == .disconnected {
                    isStarting = false
                    #if os(iOS)
                        // VPN4TV: the start came to nothing (VPN4TVHaptics);
                        // one that went up and fell back was told already.
                        if manualStartPending {
                            haptic.play(.error)
                        }
                        manualStartPending = false
                    #endif
                }
            }
        } catch is CancellationError {
            // Cancelled (cancelStart); the button may be at the next start already.
        } catch {
            isStarting = false
            #if os(iOS)
                // VPN4TV: a stop that failed, or a start that failed before
                // the status told it (VPN4TVHaptics).
                if stopping || manualStartPending {
                    haptic.play(.error)
                }
                manualStartPending = false
            #endif
            alert = AlertState(action: stopping ? "stop service" : "start service", error: error)
        }
    }

    #if os(iOS)
        /// VPN4TV: Connect brought the tunnel up: one more manual connect for
        /// the Siri tip (VPN4TVSiriTip), and Start (StartServiceIntent) with this key
        /// for the system's suggestions (iOS 17 and later).
        private func manualConnectSucceeded() {
            VPN4TVSiriTip.recordManualConnect()
            if #available(iOS 17.0, *) {
                VPN4TVIntentDonations.connected(key: selectedProfile)
            }
            // VPN4TV: felt as well as seen (VPN4TVHaptics), and one more
            // connect that was of use for the rating request.
            haptic.play(.success)
            VPN4TVReviewRequest.recordConnect()
            if VPN4TVReviewRequest.isDue() {
                requestReviewSoon()
            }
        }

        /// VPN4TV: the App Store rating request, not over the connect itself:
        /// a moment after it, with the VPN still up, the app in front and
        /// nothing else open over Home.
        private func requestReviewSoon() {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2 * NSEC_PER_SEC)
                guard UIApplication.shared.applicationState == .active,
                      environments.extensionProfile?.status == .connected,
                      !showOnboarding, !showServers, !showProfiles, !showAllowVPN, alert == nil,
                      VPN4TVReviewRequest.isDue()
                else {
                    return
                }
                VPN4TVReviewRequest.recordRequest()
                reviewRequests &+= 1
            }
        }
    #endif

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
            openOnboarding()
        } label: {
            // VPN4TV: wraps at large text sizes instead of shrinking and then
            // cutting the text (HIG, typography › Dynamic Type).
            // VPN4TV: where the key is bought in the app nothing says «via
            // Telegram» (Android: link_add_key).
            Group {
                if billing.buysInStore {
                    Label("Buy or Add a Key →", systemImage: "key.fill")
                } else {
                    Label("Add Key via Telegram →", systemImage: "paperplane.fill")
                }
            }
                .font(.headline)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        // The arrow is for the eye; VoiceOver would read it out.
        .accessibilityLabel(billing.buysInStore ? Text("Buy or Add a Key") : Text("Add Key via Telegram"))
        .accessibilityIdentifier("vpn4tv.addKey")
    }

    // MARK: - actions

    #if os(iOS)
        /// VPN4TV: a key dropped on Home on the iPad, added as a pasted one:
        /// Home then shows it, selected.
        private func addDroppedKey(_ text: String, name: String?) {
            guard !addingDroppedKey else { return }
            addingDroppedKey = true
            Task {
                do {
                    try await VPN4TVKeyImport.add(text, name: name, environments: environments)
                    haptic.play(.success)
                    VPN4TVAccessibility.announce(String(localized: "Key added!"))
                } catch {
                    haptic.play(.error)
                    alert = AlertState(action: "import profile", error: error)
                }
                addingDroppedKey = false
            }
        }
    #endif

    /// VPN4TV: the sheet a quick action, a widget or the menu bar asked for
    /// (VPN4TVHomeRouter). One of Home's sheets is up at a time: another one
    /// closes first. The server list only while connected, as Home's own
    /// button: without the running core it would be empty; with the list
    /// beside Home there is nothing to open (the menu bar's Test latency
    /// starts its test there). Connect (the icon's, the log's, the menu
    /// bar's, when the VPN cannot simply start) and Disconnect do what
    /// pressing Home's button does; Update key what the bar's button does;
    /// Keys… opens the keys under the key's name when the servers stand
    /// beside Home; a Top Shelf card's server is connected to by Home itself
    /// (connectToServer).
    private func openRequestedSheet() {
        guard let request = router.take() else { return }
        switch request {
        case .servers:
            guard profile.status.isConnectedStrict, !showServers, !serversBeside else { return }
        case .testLatency:
            guard profile.status.isConnectedStrict, serverGroup != nil else { return }
            latencyTestRequested = true
            guard !serversBeside, !showServers else { return }
        case .keys:
            // Without a key the sheet, whose empty list has Add Key and Paste.
            if keysOpenInline, selectedProfile != nil {
                withAnimation(.easeInOut(duration: 0.2)) {
                    keysExpanded = true
                }
                return
            }
            guard !showProfiles else { return }
        case .addKey:
            guard !showOnboarding else { return }
        case .connect:
            // Only a VPN that is off: Connect never turns a running one off.
            guard (environments.extensionProfile?.status ?? .disconnected) == .disconnected, !isStarting else { return }
        case .disconnect:
            // Only a VPN that is on, as Home's button reads Disconnect.
            if showsDisconnect, connectEnabled {
                pressConnect()
            }
            return
        case .updateKey:
            if canUpdateSelected {
                Task { await updateSubscription() }
            }
            return
        case let .connectServer(tag):
            // VPN4TV: no sheet: Home connects, or switches, itself.
            connectToServer(tag)
            return
        }
        #if os(iOS)
            let another = showOnboarding || showServers || showProfiles || showAllowVPN
            showAllowVPN = false
        #else
            let another = showOnboarding || showServers || showProfiles
        #endif
        showOnboarding = false
        showServers = false
        showProfiles = false
        guard another else {
            presentRequested(request)
            return
        }
        // The closing sheet must be gone before the next one comes.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 600 * NSEC_PER_MSEC)
            presentRequested(request)
        }
    }

    private func presentRequested(_ request: VPN4TVHomeRouter.Request) {
        switch request {
        case .servers, .testLatency:
            showServers = true
        case .keys:
            showProfiles = true
        case .addKey:
            openOnboarding()
        case .connect:
            // The key list read first (a cold launch by the icon's
            // Connect): without a key Connect opens Add Key.
            Task { @MainActor in
                for _ in 0 ..< 30 where !profilesLoaded {
                    try? await Task.sleep(nanoseconds: 100 * NSEC_PER_MSEC)
                }
                pressConnect()
            }
        case .disconnect, .updateKey, .connectServer:
            break
        }
    }

    /// VPN4TV: a card of Apple TV's Top Shelf (vpn4tv://connect?server=…):
    /// only a server of the selected key as its configuration lists it, for
    /// any app on the TV can open the link. The server list and the keys
    /// close, so Home shows what happens. A VPN that is off connects as
    /// Connect does, and once the tunnel is up the server is selected as the
    /// server list selects it (the core keeps it for the next start); one
    /// that is on only switches. A start that fails, a Disconnect or another
    /// card meanwhile ends it.
    private func connectToServer(_ tag: String) {
        serverSwitch?.cancel()
        serverSwitch = Task { @MainActor in
            // The key list read first (a cold launch by the card).
            for _ in 0 ..< 30 where !profilesLoaded {
                try? await Task.sleep(nanoseconds: 100 * NSEC_PER_MSEC)
            }
            guard let key = selectedProfile,
                  let servers = await VPN4TVTopShelf.servers(of: key), servers.contains(tag),
                  !Task.isCancelled
            else {
                return
            }
            showServers = false
            showProfiles = false
            // A stop under way ends first.
            for _ in 0 ..< 50 where profile.status == .disconnecting {
                try? await Task.sleep(nanoseconds: 200 * NSEC_PER_MSEC)
            }
            // A start already under way is waited for.
            if profile.status == .disconnected, !isStarting, !profile.isPreparing {
                pressConnect()
            }
            guard await waitUntilConnected() else { return }
            await selectServer(tag)
        }
    }

    /// Until the tunnel is up; false when its start failed or was stopped,
    /// another card came, or it took longer than any start does.
    private func waitUntilConnected() async -> Bool {
        let deadline = Date().addingTimeInterval(60)
        while !profile.status.isConnectedStrict {
            if Task.isCancelled || Date() > deadline {
                return false
            }
            if profile.status == .disconnected || profile.status == .invalid, !isStarting, !profile.isPreparing {
                return false
            }
            try? await Task.sleep(nanoseconds: 300 * NSEC_PER_MSEC)
        }
        return true
    }

    /// The server, in the selector Home switches with, once the running
    /// core's groups have come (its command server answers by then).
    private func selectServer(_ tag: String) async {
        let deadline = Date().addingTimeInterval(15)
        while !Task.isCancelled, profile.status.isConnectedStrict, Date() < deadline {
            if let group = serverGroup, group.items.contains(where: { $0.tag == tag }) {
                guard group.selected != tag else { return }
                let groupTag = group.tag
                let previous = group.selected
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try CommandTarget.selectServer(CommandTarget.standaloneClient(), group: groupTag, tag: tag, previous: previous)
                    }.value
                } catch {
                    alert = AlertState(action: "select outbound", error: error)
                }
                return
            }
            try? await Task.sleep(nanoseconds: 300 * NSEC_PER_MSEC)
        }
    }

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

    /// VPN4TV: a key shared to VPN4TV from another app waits to be added
    /// (the iPhone and the iPad).
    private var sharedKeyWaiting: Bool {
        #if os(iOS)
            VPN4TVShareInbox.hasPending
        #else
            false
        #endif
    }

    private func loadSubscriptionInfo() async {
        guard let id = selectedProfile?.id else {
            subscriptionInfo = nil
            return
        }
        subscriptionInfo = await SubscriptionInfo.load(profileID: id)
    }

    /// The add-key screen; `keysBefore`: see KeyArrivals.
    private func openOnboarding(keysBefore: Int? = nil) {
        keysBeforeOnboarding = keysBefore ?? KeyArrivals.shared.count
        showOnboarding = true
    }

    #if DEBUG
        /// VPN4TV: a key and its servers made up for pictures of the app
        /// (-FASTLANE_SNAPSHOT); `-vpn4tv.shot servers|buy|keys` opens a sheet,
        /// `ended|starting` shows Home after a connection that ended by itself
        /// and during a start, `notice|date|othervpn` with a notice, `error` an
        /// error's alert.
        private func showSample() {
            profiles = [Profile(id: 1, name: "VPN4TV Premium", type: .remote, path: "", remoteURL: "https://api.vpn4tv.com/", lastUpdated: Date())]
            profilesLoaded = true
            selectedProfileID = 1
            environments.emptyProfiles = false
            subscriptionInfo = try? JSONDecoder().decode(SubscriptionUserInfo.self, from: Data(#"{"expireEpochSec":1830124800}"#.utf8))
            switch UserDefaults.standard.string(forKey: "vpn4tv.shot") {
            case "servers": showServers = true
            case "buy", "buy-again": showOnboarding = true
            case "keys": showProfiles = true
            case "ended": ended = .system
            case "starting": isStarting = true
            case "notice": notice = .serverLeftOut(1)
            case "date": notice = .wrongDate("1 января 2020 г.")
            case "othervpn": notice = .otherVPN("WireGuard")
            case "error": alert = AlertState(action: "start service", error: NSError(domain: "sample", code: 1, userInfo: [NSLocalizedDescriptionKey: "initialize outbound[3]: invalid public_key"]))
            default: break
            }
        }
    #endif

    private func reload() async {
        #if DEBUG
            if Variant.screenshotMode {
                showSample()
                return
            }
        #endif
        // VPN4TV: before the list is read: a key that comes meanwhile is not
        // in it, and its own reload follows (profileUpdate).
        let keysBefore = KeyArrivals.shared.count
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
            // VPN4TV: the widgets ask for a key when there is none, and show
            // the server recorded for this key only.
            VPN4TVWidgetState.recordKeys(count: list.count, selectedID: list.isEmpty ? nil : selectedProfileID)
            // VPN4TV: not over a key that the app is adding, from a link or
            // shared from another app (MainView: KeyArrivals, and until it
            // begins VPN4TVShareInbox): the list gets it, or the app says why
            // it was not added.
            if list.isEmpty, !didAutoOnboard, !sharedKeyWaiting,
               !KeyArrivals.shared.wasOffered, KeyArrivals.shared.count == keysBefore
            {
                didAutoOnboard = true
                openOnboarding(keysBefore: keysBefore)
            }
        }
        await loadSubscriptionInfo()
        // VPN4TV: the Top Shelf's row of servers follows the selected key,
        // its update and its expiry (VPN4TVTopShelf; the TV only).
        #if os(tvOS)
            await VPN4TVTopShelf.refreshKey()
        #endif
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
                    #if os(macOS)
                        .controlSize(.small)
                    #endif
                } else {
                    Label("Update Key", systemImage: "arrow.clockwise")
                }
            }
            .disabled(isUpdating)
            .help("Update Key")
            .accessibilityLabel(Text("Update Key"))
        }
    }
#endif

#if os(iOS)
    /// VPN4TV: Home and the server list together, as the iPad and the iPhone
    /// Duo's inner display have room for (VPN4TVHomeView). On iOS 27.1
    /// ArrangementView's split (HIG, designing for iPhone Duo › arrangement
    /// views: a layout of two views side by side translates to a split
    /// arrangement; navigation stays around it, here the tab's stack): side
    /// by side when the space is wider than tall, Home over the list when it
    /// is taller, each sized around the fold of a partly open iPhone Duo, and
    /// Home reads what is left of the fold in its own pane (Fold). Before iOS
    /// 27.1, where there is no fold, a stack that does the same. A hairline
    /// between the two.
    private struct ServersBesideHome<Home: View, Servers: View>: View {
        @ViewBuilder let home: () -> Home
        @ViewBuilder let servers: () -> Servers

        var body: some View {
            if #available(iOS 27.1, *) {
                ArrangementView {
                    home()
                } secondary: {
                    ArrangedServers(content: servers)
                }
                .arrangementViewStyle(.split)
            } else {
                GeometryReader { proxy in
                    stack(sideBySide: proxy.size.width >= proxy.size.height)
                }
            }
        }

        /// One layout for both directions from iOS 16, so a rotation keeps
        /// the two views as they are (the list's search, order and scroll).
        @ViewBuilder
        private func stack(sideBySide: Bool) -> some View {
            if #available(iOS 16.0, *) {
                let layout = sideBySide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                layout {
                    panes(sideBySide: sideBySide)
                }
            } else if sideBySide {
                HStack(spacing: 0) {
                    panes(sideBySide: true)
                }
            } else {
                VStack(spacing: 0) {
                    panes(sideBySide: false)
                }
            }
        }

        @ViewBuilder
        private func panes(sideBySide: Bool) -> some View {
            home()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            PaneSeparator(sideBySide: sideBySide)
            servers()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The list's pane in the arrangement, with the hairline on its side
    /// that faces Home (the leading side, the top).
    @available(iOS 27.1, *)
    private struct ArrangedServers<Content: View>: View {
        @Environment(\.splitArrangementAxis) private var axis
        @ViewBuilder let content: () -> Content

        var body: some View {
            content()
                .overlay(alignment: axis == .vertical ? .top : .leading) {
                    if let axis {
                        PaneSeparator(sideBySide: axis == .horizontal)
                    }
                }
        }
    }

    /// A hairline in the separator colour: upright between panes side by
    /// side, across between panes one over the other.
    private struct PaneSeparator: View {
        @Environment(\.displayScale) private var displayScale
        let sideBySide: Bool

        var body: some View {
            let width = 1 / max(displayScale, 1)
            Rectangle()
                .fill(Color(uiColor: .separator))
                .frame(width: sideBySide ? width : nil, height: sideBySide ? nil : width)
                .accessibilityHidden(true)
        }
    }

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
        /// The size of the reader it was read in.
        let size: CGSize

        private static let minimumGap: CGFloat = 24
        /// The least room a side needs to hold a part of Home.
        private static let minimumSide: CGFloat = 200

        /// The fold runs from top to bottom: the two parts side by side.
        var splitsColumns: Bool {
            frame.height >= frame.width
        }

        /// The room before the fold and after it, across its line.
        private var sides: (before: CGFloat, after: CGFloat) {
            splitsColumns
                ? (frame.minX, size.width - frame.maxX)
                : (frame.minY, size.height - frame.maxY)
        }

        /// VPN4TV: the fold divides Home, each side holding a part of it, as
        /// on the whole inner display. False when it only grazes an edge, as
        /// it does at the end of Home's pane where the server list's pane
        /// begins (ServersBesideHome): Home then keeps the usual layout,
        /// clear of it (edgeInsets).
        var dividesContent: Bool {
            min(sides.before, sides.after) >= Self.minimumSide
        }

        /// What keeps the usual layout clear of a fold at an edge: the room
        /// it takes from that edge; nothing for a fold that divides Home.
        var edgeInsets: EdgeInsets {
            guard !dividesContent else { return EdgeInsets() }
            let (before, after) = sides
            if splitsColumns {
                return before < after
                    ? EdgeInsets(top: 0, leading: frame.maxX, bottom: 0, trailing: 0)
                    : EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: size.width - frame.minX)
            }
            return before < after
                ? EdgeInsets(top: frame.maxY, leading: 0, bottom: 0, trailing: 0)
                : EdgeInsets(top: 0, leading: 0, bottom: size.height - frame.minY, trailing: 0)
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
                    return Fold(frame: crossing, size: proxy.size)
                }
            }
            return nil
        }
    }
#endif
