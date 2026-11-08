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
                return Text("Connecting...")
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
                Task { @MainActor in runQuickAction() }
            }
            .sheet(isPresented: $showGroups) {
                GroupsSheetContent()
            }
            .sheet(isPresented: $showConnections) {
                ConnectionsSheetContent()
            }
            .onAppear {
                environments.postReload()
            }
            .alert($alert)
            .globalChecks()
            .onChangeCompat(of: scenePhase) { newValue in
                if newValue == .active {
                    environments.postReload()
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

    /// Connect or Disconnect from the icon's menu, as Home's button does; with
    /// no VPN configuration (or a remote device in control) the window shows
    /// what comes first.
    private func runQuickAction() {
        guard let action = quickActions.pending, !environments.extensionProfileLoading else { return }
        quickActions.pending = nil
        guard dataNoticeAccepted, environments.remoteServer == nil, let profile = environments.extensionProfile else { return }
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

    private func openURL(url: URL) {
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
        } else if ProxyURIImporter.canHandle(url) {
            Task {
                do {
                    try await ProxyURIImporter.importURL(url)
                    environments.profileUpdate.send()
                    environments.selectedProfileUpdate.send()
                } catch {
                    alert = AlertState(action: "import profile from URL", error: error)
                    return
                }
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
            alert = AlertState(errorTitle: String(localized: "Couldn't open the link"), message: String(localized: "VPN4TV doesn't open links like this: \(url.absoluteString)"))
        }
    }
}
