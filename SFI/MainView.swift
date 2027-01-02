import ApplicationLibrary
import Libbox
import Library
import NetworkExtension
import SwiftUI

struct MainView: View {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var environments: ExtensionEnvironments

    @State private var selection = NavigationPage.dashboard
    @State private var importProfile: LibboxProfileContent?
    @State private var importRemoteProfile: LibboxImportRemoteProfile?
    @State private var alert: AlertState?
    @State private var showGroups = false
    @State private var showConnections = false
    @State private var buttonState = ButtonVisibilityState()
    @State private var initializedTabs: Set<NavigationPage> = []
    /// VPN4TV: the data notice was accepted (App Review 5.4): until then it is
    /// the whole window, before the VPN permission and before any tab. Read
    /// once: a test's launch argument may keep the stored flag NO.
    @State private var dataNoticeAccepted = VPN4TVDataNoticeView.shown
    /// A link opened while the notice is up: imported once it is accepted.
    @State private var pendingURL: URL?
    /// VPN4TV: the Home Screen quick action, from the scene delegate.
    @ObservedObject private var quickActions = QuickActionCenter.shared
    /// VPN4TV: a key added from a link, or not, felt (VPN4TVHaptics).
    @State private var haptic = VPN4TVHapticTrigger()
    /// VPN4TV: keys shared to VPN4TV from other apps are being added
    /// (VPN4TVShareInbox): one run for the whole app, not one per window, or
    /// two windows of the iPad would read the same files and add each key
    /// twice (addSharedKeys).
    @MainActor private static var addingSharedKeys = false
    /// VPN4TV: this window's way to its Home (VPN4TVHomeRouter): the quick
    /// actions it runs, the log's Connect, the menu bar's commands go to the
    /// Home of this window, not of another window of the iPad.
    @StateObject private var homeRouter = VPN4TVHomeRouter()
    /// VPN4TV: the menu bar's Find in Log… (⌘F), until the log takes it.
    @State private var logSearchRequested = false

    private let profileEditor: (Binding<String>, Bool) -> AnyView = { text, isEditable in
        AnyView(ProfileEditorWrapperView(text: text, isEditable: isEditable))
    }

    private var tabViewContent: some View {
        TabView(selection: $selection) {
            ForEach(NavigationPage.allCases, id: \.self) { page in
                NavigationStackCompat {
                    tabContent(for: page)
                }
                .tag(page)
                .tabItem { page.label }
            }
        }
    }

    var body: some View {
        gatedBody
            .vpn4tvHaptics(haptic)
            // VPN4TV: what this window offers the iPad's menu bar
            // (VPN4TVCommands): nothing before the data notice is accepted,
            // nothing while a remote device is in control.
            .background {
                WindowCommandsPublisher(
                    profile: environments.extensionProfile ?? .unconfigured,
                    router: homeRouter,
                    isAvailable: dataNoticeAccepted && environments.remoteServer == nil,
                    perform: performCommand
                )
            }
            .handlesExternalEvents(preferring: [], allowing: ["*"])
            .onOpenURL { url in
                // VPN4TV: an import sends the install's number to the key's
                // server: not before the notice that says so.
                if dataNoticeAccepted {
                    openURL(url: url)
                } else {
                    pendingURL = url
                }
            }
    }

    @ViewBuilder
    private var gatedBody: some View {
        if !dataNoticeAccepted {
            VPN4TVDataNoticeView.firstUse {
                dataNoticeAccepted = true
                if let url = pendingURL {
                    pendingURL = nil
                    // Once the tabs are up: the import's questions show there.
                    DispatchQueue.main.async { openURL(url: url) }
                }
            }
        } else if Variant.screenshotMode {
            mainBody.preferredColorScheme(.dark)
        } else {
            mainBody
        }
    }

    @ViewBuilder
    private func tabContent(for page: NavigationPage) -> some View {
        // VPN4TV: no bottom status pill (accessoryInset). Home has its own connect
        // button and status; the pill only repeated them on every tab.
        let content = page.contentView
            .navigationTitle(page.title)
            .onAppear {
                if !initializedTabs.contains(page) {
                    DispatchQueue.main.async {
                        initializedTabs.insert(page)
                    }
                }
            }
        if page == .logs || page == .dashboard {
            // VPN4TV: Home has the bar too, titled as its tab in one line (not
            // the app's name: HIG, toolbars › titles), with Update key in it at
            // the bar's size; the content scrolls under it with the system's
            // edge effect.
            content.navigationBarTitleDisplayMode(.inline)
        } else {
            content
        }
    }

    @ViewBuilder
    private var accessoryInset: some View {
        if environments.remoteServer != nil {
            remoteStatusBarPill
        } else if let profile = environments.extensionProfile, !environments.extensionProfileLoading, !environments.emptyProfiles {
            AccessoryInset(profile: profile) {
                statusBarPill
            } fab: {
                fabInset
            }
        }
    }

    private var fabInset: some View {
        HStack {
            Spacer()
            FABStartButton()
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    private var statusBarPill: some View {
        bottomAccessoryContent
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .modifier(AccessoryPillBackgroundModifier(cornerRadius: 22))
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 12)
    }

    private var remoteStatusBarPill: some View {
        remoteAccessoryContent
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .modifier(AccessoryPillBackgroundModifier(cornerRadius: 22))
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 12)
    }

    private var remoteAccessoryContent: some View {
        HStack(spacing: 12) {
            RemoteStatusText(
                commandClient: environments.commandClient,
                serverName: environments.remoteServer?.displayName ?? ""
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            NavigationButtonsView(
                showGroupsButton: buttonState.showGroupsButton,
                showConnectionsButton: buttonState.showConnectionsButton,
                groupsCount: buttonState.groupsCount,
                connectionsCount: buttonState.connectionsCount,
                onGroupsTap: { showGroups = true },
                onConnectionsTap: { showConnections = true }
            )
            Divider()
            Button {
                environments.exitRemoteControl()
            } label: {
                Label("Disconnect", systemImage: "antenna.radiowaves.left.and.right.slash")
                    .labelStyle(.iconOnly)
            }
        }
        .padding(.horizontal)
        .tint(.primary)
        .buttonStyle(BarItemButtonStyle())
    }

    private struct RemoteStatusText: View {
        @ObservedObject var commandClient: CommandClient
        let serverName: String

        var body: some View {
            statusText
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }

        private var statusText: Text {
            if commandClient.isConnected {
                return Text(serverName)
            } else {
                return Text("Connecting…")
            }
        }
    }

    private struct AccessoryPillBackgroundModifier: ViewModifier {
        let cornerRadius: CGFloat
        func body(content: Content) -> some View {
            if #available(iOS 26.0, *), !Variant.debugNoIOS26 {
                content.glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            } else {
                content.background(.bar, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
        }
    }

    private var bottomAccessoryContent: some View {
        HStack(spacing: 12) {
            if let profile = environments.extensionProfile {
                StatusText(profile: profile)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
            NavigationButtonsView(
                showGroupsButton: buttonState.showGroupsButton,
                showConnectionsButton: buttonState.showConnectionsButton,
                groupsCount: buttonState.groupsCount,
                connectionsCount: buttonState.connectionsCount,
                onGroupsTap: { showGroups = true },
                onConnectionsTap: { showConnections = true }
            )
            Divider()
            StartStopButton(showsRuntimeDuration: true)
        }
        .padding(.horizontal)
        .tint(.primary)
        .buttonStyle(BarItemButtonStyle())
    }

    private struct BarItemButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.5 : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }

    private var mainBody: some View {
        tabViewContent
            .onAppear {
                updateButtonVisibility()
            }
            .onReceive(environments.commandClient.$groups) { _ in
                Task { @MainActor in updateButtonVisibility() }
            }
            .onReceive(environments.commandClient.$connections) { _ in
                Task { @MainActor in updateButtonVisibility() }
            }
            .onReceive(environments.commandClient.$hasAnyConnection) { _ in
                Task { @MainActor in updateButtonVisibility() }
            }
            .onReceive(environments.commandClient.$isConnected) { _ in
                Task { @MainActor in updateButtonVisibility() }
            }
            .onReceive(environments.commandClient.statusPublisher) { _ in
                Task { @MainActor in updateButtonVisibility() }
            }
            .onReceive(environments.$remoteServer) { _ in
                Task { @MainActor in updateButtonVisibility() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .NEVPNStatusDidChange)) { _ in
                Task { @MainActor in updateButtonVisibility() }
            }
            .onReceive(environments.$extensionProfile) { _ in
                Task { @MainActor in updateButtonVisibility() }
            }
            .onReceive(environments.$emptyProfiles) { _ in
                Task { @MainActor in updateButtonVisibility() }
            }
            // VPN4TV: the quick action follows the tunnel, and a tap on it runs
            // once the VPN's configuration has loaded. None while a remote
            // device is in control (runQuickAction would drop the tap): it
            // goes with the remote device's arrival and comes back after it.
            .onReceive(environments.$extensionProfile) { profile in
                let status = profile?.status ?? .disconnected
                Task { @MainActor in
                    guard environments.remoteServer == nil else { return }
                    QuickActionCenter.shared.offer(for: status)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .NEVPNStatusDidChange)) { notification in
                guard let status = (notification.object as? NEVPNConnection)?.status else { return }
                Task { @MainActor in
                    guard environments.remoteServer == nil else { return }
                    QuickActionCenter.shared.offer(for: status)
                }
            }
            // VPN4TV: the server is the Connect and Disconnect items' subtitle.
            .onReceive(NotificationCenter.default.publisher(for: .vpn4tvServerChanged)) { _ in
                Task { @MainActor in
                    guard environments.remoteServer == nil else { return }
                    QuickActionCenter.shared.offer(for: environments.extensionProfile?.status ?? .disconnected)
                }
            }
            // The new value: the publisher sends it before the property holds it.
            .onReceive(environments.$remoteServer) { server in
                Task { @MainActor in
                    if server != nil {
                        QuickActionCenter.shared.withdraw()
                    } else {
                        QuickActionCenter.shared.offer(for: environments.extensionProfile?.status ?? .disconnected)
                    }
                }
            }
            .onReceive(quickActions.$pending) { _ in
                Task { @MainActor in runQuickAction() }
            }
            .onReceive(environments.$extensionProfileLoading) { _ in
                Task { @MainActor in
                    runQuickAction()
                    addSharedKeys()
                }
            }
            // VPN4TV: a key shared from another app while VPN4TV runs (the
            // share extension's Darwin notification), added at once when the
            // app is in front; else when it comes there (scenePhase below).
            .onReceive(NotificationCenter.default.publisher(for: .vpn4tvSharedKey)) { _ in
                Task { @MainActor in
                    if scenePhase == .active {
                        addSharedKeys()
                    }
                }
            }
            .sheet(isPresented: $showGroups) {
                GroupsSheetContent()
            }
            .sheet(isPresented: $showConnections) {
                ConnectionsSheetContent()
            }
            .onAppear {
                environments.postReload()
                VPN4TVShareInbox.startObserving()
                addSharedKeys()
            }
            .alert($alert)
            .globalChecks()
            .onChangeCompat(of: scenePhase) { newValue in
                if newValue == .active {
                    environments.postReload()
                    addSharedKeys()
                }
            }
            .onChangeCompat(of: selection) { newValue in
                if newValue == .logs {
                    environments.connect()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .reportReceived)) { _ in
                // VPN4TV: a report from an Apple TV lands in Settings >
                // Diagnostics; no jump to a tab.
                Task {
                    await environments.crashReportManager.refresh()
                    await environments.oomReportManager.refresh()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .navigateToSettingsPage)) { notification in
                guard notification.object is SettingsPage else { return }
                selection = .settings
            }
            .environment(\.selection, $selection)
            .environment(\.importProfile, $importProfile)
            .environment(\.importRemoteProfile, $importRemoteProfile)
            .environment(\.profileEditor, profileEditor)
            .environment(\.vpn4tvHomeRouter, homeRouter)
            .environment(\.vpn4tvLogSearchRequested, $logSearchRequested)
    }

    /// VPN4TV: a command of the iPad's menu bar for this window
    /// (VPN4TVCommands). The connection's commands show Home and go to it,
    /// as its own buttons do (the VPN permission, Add Key without a key);
    /// Find in Log… shows the log with its search.
    private func performCommand(_ command: VPN4TVWindowCommand) {
        switch command {
        case let .page(page):
            selection = page
        case .findInLog:
            selection = .logs
            logSearchRequested = true
        case .connect:
            selection = .dashboard
            homeRouter.open(.connect)
        case .disconnect:
            selection = .dashboard
            homeRouter.open(.disconnect)
        case .updateKey:
            selection = .dashboard
            homeRouter.open(.updateKey)
        case .servers:
            selection = .dashboard
            homeRouter.open(.servers)
        case .keys:
            selection = .dashboard
            homeRouter.open(.keys)
        case .testLatency:
            selection = .dashboard
            homeRouter.open(.testLatency)
        }
    }

    private func updateButtonVisibility() {
        var newState = buttonState
        if environments.remoteServer != nil {
            newState.update(remoteClient: environments.commandClient)
        } else {
            newState.update(
                profile: environments.extensionProfile,
                commandClient: environments.commandClient
            )
        }
        if newState != buttonState {
            buttonState = newState
        }
    }

    /// Connect or Disconnect from the icon's menu, as Home's button does;
    /// Servers and Add Key (the icon's menu or a widget's link) on Home, and
    /// a widget's tap opens Home. Home stands without the VPN configuration
    /// too: Add Key works as ever, and Connect goes the way Home's own
    /// Connect does then (the VPN permission). The small widget's Connect
    /// before the VPN is allowed (vpn4tv://connect) does that too, and only
    /// then: once the configuration exists, the link (any app may open it)
    /// shows Home and starts nothing. With a remote device in control
    /// nothing is done beyond showing Home.
    private func runQuickAction() {
        guard let action = quickActions.pending, !environments.extensionProfileLoading else { return }
        quickActions.pending = nil
        guard dataNoticeAccepted else { return }
        if action == .home {
            selection = .dashboard
            return
        }
        if action == .allowVPN {
            selection = .dashboard
            if environments.remoteServer == nil, environments.extensionProfile == nil {
                homeRouter.open(.connect)
            }
            return
        }
        guard environments.remoteServer == nil else { return }
        if action == .servers || action == .addKey {
            selection = .dashboard
            if action == .addKey {
                // A key needs no VPN configuration.
                homeRouter.open(.addKey)
            } else if environments.extensionProfile?.status.isConnectedStrict == true {
                // The list comes from the running core: with the VPN off
                // Home shows Connect, as its own server button is not there.
                homeRouter.open(.servers)
            }
            return
        }
        guard let profile = environments.extensionProfile else {
            // VPN4TV: the VPN is not allowed yet: Connect asks for it on
            // Home, as a press of Home's Connect does, and connects.
            if action == .connect {
                selection = .dashboard
                homeRouter.open(.connect)
            }
            return
        }
        Task {
            do {
                switch action {
                case .connect where profile.status == .disconnected:
                    try await profile.start()
                case .disconnect where profile.status.isStarted:
                    try await profile.stop()
                default:
                    break
                }
            } catch {
                alert = AlertState(action: action == .connect ? "start service" : "stop service", error: error)
            }
        }
    }

    /// VPN4TV: this window's commands for the menu bar, published for its
    /// scene (focusedSceneValue) and following the tunnel and Home.
    private struct WindowCommandsPublisher: View {
        @ObservedObject var profile: ExtensionProfile
        @ObservedObject var router: VPN4TVHomeRouter
        let isAvailable: Bool
        let perform: (VPN4TVWindowCommand) -> Void

        var body: some View {
            if isAvailable {
                Color.clear
                    .focusedSceneValue(\.vpn4tvWindowCommands, VPN4TVWindowCommands(
                        status: profile.status,
                        isPreparing: profile.isPreparing,
                        home: router.state,
                        perform: perform
                    ))
                    .accessibilityHidden(true)
            } else {
                Color.clear
                    .accessibilityHidden(true)
            }
        }
    }

    private struct AccessoryInset<StatusBar: View, FAB: View>: View {
        @ObservedObject var profile: ExtensionProfile
        @ViewBuilder let statusBar: () -> StatusBar
        @ViewBuilder let fab: () -> FAB

        var body: some View {
            ZStack(alignment: .bottomTrailing) {
                if profile.status == .disconnected {
                    fab()
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    statusBar()
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: profile.status)
        }
    }

    private struct FABStartButton: View {
        @EnvironmentObject private var environments: ExtensionEnvironments
        @State private var alert: AlertState?

        var body: some View {
            Button {
                guard let profile = environments.extensionProfile else { return }
                Task {
                    do {
                        try await profile.start()
                    } catch {
                        alert = AlertState(action: "start service", error: error)
                    }
                }
            } label: {
                Label("Start", systemImage: "play.fill")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 56, height: 56)
                    .modifier(FABBackgroundModifier())
                    .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(environments.extensionProfile == nil || environments.emptyProfiles)
            .alert($alert)
        }

        private struct FABBackgroundModifier: ViewModifier {
            func body(content: Content) -> some View {
                if #available(iOS 26.0, *), !Variant.debugNoIOS26 {
                    content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                } else {
                    content.background(.bar, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
        }
    }

    private struct StatusText: View {
        @ObservedObject var profile: ExtensionProfile

        var body: some View {
            statusText
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
        }

        private var statusText: Text {
            switch profile.status {
            case .disconnected:
                return Text("Stopped")
            case .connecting:
                return Text("Starting")
            case .connected:
                return Text("Started")
            case .reasserting:
                return Text("Reasserting")
            case .disconnecting:
                return Text("Stopping")
            default:
                return Text("Unknown")
                    .foregroundColor(.red)
            }
        }
    }

    /// VPN4TV: the keys shared to VPN4TV from other apps («Поделиться» →
    /// VPN4TV in Telegram, Safari, Notes), kept by the share extension in the
    /// App Group (VPN4TVShareInbox), added as a pasted key is
    /// (VPN4TVKeyImport): only once the data notice was accepted (mainBody
    /// stands only then), once the VPN configuration has loaded (a running
    /// tunnel switches to the new key), one after the other, each tried once.
    /// Home then shows the new key, selected; a key that could not be added
    /// says why, as a link that could not be. The window that takes them
    /// does it: the guard is the whole app's, checked and set before the
    /// files are read, so a second window's call (the same notification,
    /// both windows coming to the front) finds the run under way.
    private func addSharedKeys() {
        guard dataNoticeAccepted, !Self.addingSharedKeys, !environments.extensionProfileLoading else { return }
        let items = VPN4TVShareInbox.pending()
        guard !items.isEmpty else { return }
        Self.addingSharedKeys = true
        KeyArrivals.shared.expect()
        Task { @MainActor in
            var added = false
            for item in items {
                do {
                    try await VPN4TVKeyImport.add(item.text, environments: environments)
                    added = true
                } catch {
                    haptic.play(.error)
                    alert = AlertState(action: "import profile", error: error)
                }
                VPN4TVShareInbox.remove(item)
            }
            if added {
                selection = .dashboard
                haptic.play(.success)
                VPN4TVAccessibility.announce(String(localized: "Key added!"))
            }
            Self.addingSharedKeys = false
            KeyArrivals.shared.settled()
            // Shared while these were being added (not one that could not be
            // removed: each is tried once).
            let tried = Set(items.map(\.file))
            if VPN4TVShareInbox.pending().contains(where: { !tried.contains($0.file) }) {
                addSharedKeys()
            }
        }
    }

    private func openURL(url: URL) {
        // VPN4TV: a widget's link to a screen (vpn4tv://home, servers,
        // add-key), before the key links of the same scheme: the quick
        // actions' way, with their rules.
        if let link = VPN4TVDeepLink(url) {
            quickActions.pending = QuickAction(link)
            return
        }
        // VPN4TV: whatever comes of it, a key, a question or the reason why
        // not, the add-key screen does not open by itself over it.
        KeyArrivals.shared.offered()
        if url.host == "import-remote-profile" {
            var error: NSError?
            importRemoteProfile = LibboxParseRemoteProfileImportLink(url.absoluteString, &error)
            if let error {
                alert = AlertState(action: "parse remote profile import link", error: error)
            }
        } else if url.pathExtension == "bpf" {
            do {
                importProfile = try url.withSecurityScopedAccess {
                    try .from(Data(contentsOf: url))
                }
            } catch {
                alert = AlertState(action: "import profile from URL", error: error)
            }
        } else if KeyFile.isOne(url) {
            // VPN4TV: a key from Files, Mail or Telegram: added as one shared
            // from there is. The system has put a copy into the app's Inbox.
            KeyArrivals.shared.expect()
            Task {
                defer {
                    KeyArrivals.shared.settled()
                    if url.deletingLastPathComponent().lastPathComponent == "Inbox" { try? FileManager.default.removeItem(at: url) }
                }
                do {
                    let file = try KeyFile.read(url)
                    try await VPN4TVKeyImport.add(file.key, name: file.name, environments: environments)
                    selection = .dashboard
                    haptic.play(.success)
                    VPN4TVAccessibility.announce(String(localized: "Key added!"))
                } catch {
                    haptic.play(.error)
                    alert = AlertState(action: "import profile", error: error)
                }
            }
        } else if ProxyURIImporter.canHandle(url) {
            // VPN4TV: said before the import starts: Home, reading its list
            // without a key meanwhile, does not open the add-key screen over
            // the key on its way, and tells that it is being added.
            KeyArrivals.shared.expect()
            Task {
                do {
                    try await ProxyURIImporter.importURL(url)
                    environments.profileUpdate.send()
                    environments.selectedProfileUpdate.send()
                    haptic.play(.success)
                    KeyArrivals.shared.settled()
                } catch {
                    KeyArrivals.shared.settled()
                    haptic.play(.error)
                    alert = AlertState(action: "import profile from URL", error: error)
                    return
                }
                // VPN4TV: its updates are scheduled now, as after any other
                // import, not from the next launch.
                await ProfileUpdateTask.scheduleAfterImport()
                // VPN4TV: the imported profile is the selected one now: a running
                // tunnel switches to it, a stopped one starts with it next time.
                do {
                    try await environments.applySelectedProfile()
                } catch {
                    alert = AlertState(action: "reload service", error: error)
                }
            }
        } else {
            // VPN4TV: what happened, and the link itself for support.
            alert = AlertState(errorTitle: String(localized: "Couldn't Open the Link"), message: String(localized: "VPN4TV doesn't open links like this: \(url.absoluteString)"))
        }
    }
}
