import Library
import SwiftUI
#if !os(tvOS)
    import UniformTypeIdentifiers
    #if canImport(UIKit)
        import UIKit
    #elseif canImport(AppKit)
        import AppKit
    #endif
#endif

public struct LogView: View {
    @EnvironmentObject private var environments: ExtensionEnvironments

    public init() {}

    public var body: some View {
        LogViewContent(commandClient: environments.commandClient, initialSearchText: environments.logSearchText)
    }
}

private struct LogViewContent: View {
    @EnvironmentObject private var environments: ExtensionEnvironments
    @StateObject private var viewModel: LogViewModel
    #if !os(tvOS)
        @State private var confirmClear = false
    #endif
    #if os(iOS)
        /// VPN4TV: a report is on its way to support.
        @State private var sendingToSupport = false
        @State private var remoteServers: [RemoteServer] = []
        /// VPN4TV: the menu bar's Find in Log… (⌘F), taken once.
        @Environment(\.vpn4tvLogSearchRequested) private var searchRequested
        /// VPN4TV: the log in its own window (VPN4TVLogWindowView).
        @Environment(\.vpn4tvLogWindow) private var isLogWindow
    #endif

    init(commandClient: CommandClient, initialSearchText: String = "") {
        _viewModel = StateObject(wrappedValue: LogViewModel(commandClient: commandClient, searchText: initialSearchText))
    }

    var body: some View {
        #if os(tvOS)
            VStack(spacing: 0) {
                TVLogControls(viewModel: viewModel)
                LogContentInnerView(dataModel: viewModel.dataModel, viewModel: viewModel)
            }
        #else
            contentWithToolbar
                .onDisappear {
                    environments.logSearchText = viewModel.searchText
                }
                .alert($viewModel.alert)
                // Attached to the page, not to the toolbar button, which iOS 26
                // may move into the bar's overflow menu.
                .confirmationDialog("Clear the log?", isPresented: $confirmClear, titleVisibility: .visible) {
                    Button("Clear Log", role: .destructive) {
                        viewModel.dataModel.clearLogs()
                    }
                    Button("Cancel", role: .cancel) {}
                }
                .background(
                    LogExportView(
                        dataModel: viewModel.dataModel,
                        alert: $viewModel.alert
                    )
                )
            #if os(iOS)
                .onAppear {
                    Task { await reloadRemoteServers() }
                    takeSearchRequest()
                }
                .onReceive(NotificationCenter.default.publisher(for: .remoteServersUpdated)) { _ in
                    Task { await reloadRemoteServers() }
                }
                .onChangeCompat(of: searchRequested.wrappedValue) { _ in
                    takeSearchRequest()
                }
            #endif
        #endif
    }

    #if os(iOS)
        /// VPN4TV: ⌘F from the menu bar opens the search field, from iOS 17
        /// with the field active (searchable's isPresented); before, the
        /// field stands above the log anyway.
        private func takeSearchRequest() {
            guard searchRequested.wrappedValue else { return }
            searchRequested.wrappedValue = false
            if #available(iOS 17.0, *) {
                viewModel.isSearching = true
            }
        }

        /// VPN4TV: «Открыть в новом окне» where the system allows several
        /// windows (the iPad), not in the log's own window; from iOS 16.1,
        /// which has the scene for it.
        private var opensNewWindow: Bool {
            !isLogWindow && UIApplication.shared.supportsMultipleScenes
        }

        @ViewBuilder
        private var newWindowButton: some View {
            if #available(iOS 16.1, *) {
                OpenLogWindowButton()
            }
        }
    #endif

    #if !os(tvOS)
        /// VPN4TV: the level above the list (LogLevelRow), as Android's chips.
        private var searchableContent: some View {
            VStack(spacing: 0) {
                LogLevelRow(viewModel: viewModel)
                LogContentInnerView(dataModel: viewModel.dataModel, viewModel: viewModel)
            }
            .applySearchable(text: $viewModel.searchText, isSearching: $viewModel.isSearching, shouldShow: viewModel.isSearching)
        }

        /// The iOS 15 fallback must be excluded from macOS builds entirely: with
        /// `if #available(iOS 16.0, *)` the else branch is compile-time dead on macOS,
        /// where the compiler permits unavailable declarations, so the Xcode 27 SDK
        /// resolved the HStack's ViewBuilder.buildBlock to the macOS 26-only
        /// `TupleContent` overload. That type still lands in this view's `Body`
        /// associated type witness, and demangling it aborts on macOS < 26
        /// (TestFlight crash in swift_getAssociatedTypeWitness).
        @ViewBuilder
        private var contentWithToolbar: some View {
            #if os(iOS)
                if #available(iOS 26.0, *) {
                    glassToolbarContent
                } else if #available(iOS 16.0, *) {
                    groupedToolbarContent
                } else {
                    // iOS 15 renders only one trailing toolbar entry; group all buttons into a single item
                    searchableContent.toolbar {
                        ToolbarItem {
                            HStack {
                                pauseButton
                                shareButton
                                supportButton
                                clearButton
                            }
                        }
                    }
                }
            #else
                groupedToolbarContent
            #endif
        }

        #if os(iOS)
            /// VPN4TV: Liquid Glass groups: what the list shows (search, pause),
            /// then what is done with the log (share, clear), then the menu
            /// when there is one. Each button keeps its title for VoiceOver and
            /// for the bar's overflow menu.
            @available(iOS 26.0, *)
            private var glassToolbarContent: some View {
                searchableContent.toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        searchButton
                        pauseButton
                    }
                    ToolbarSpacer(.fixed, placement: .topBarTrailing)
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        shareButton
                        supportButton
                        clearButton
                    }
                    if !remoteServers.isEmpty {
                        ToolbarSpacer(.fixed, placement: .topBarTrailing)
                        ToolbarItem(placement: .topBarTrailing) {
                            remoteServersMenu
                        }
                    }
                    if opensNewWindow {
                        ToolbarSpacer(.fixed, placement: .topBarTrailing)
                        ToolbarItem(placement: .topBarTrailing) {
                            newWindowButton
                        }
                    }
                }
            }
        #endif

        private var groupedToolbarContent: some View {
            searchableContent.toolbar {
                ToolbarItemGroup {
                    if #available(iOS 17.0, macOS 14.0, *) {
                        searchButton
                    }
                    pauseButton
                    shareButton
                    #if os(iOS)
                        supportButton
                    #endif
                    clearButton
                    #if os(iOS)
                        if !remoteServers.isEmpty {
                            remoteServersMenu
                        }
                        if opensNewWindow {
                            newWindowButton
                        }
                    #else
                        // The share picker of macOS offers no Save or Copy.
                        LogSaveMenu(dataModel: viewModel.dataModel)
                        // VPN4TV: where Android and the desktop program have it;
                        // in Settings › Diagnostics nobody looked for it.
                        SendToSupportButton(inToolbar: true)
                    #endif
                }
            }
        }

        @available(iOS 17.0, macOS 14.0, *)
        private var searchButton: some View {
            Button(action: viewModel.toggleSearch) {
                Label("Search", systemImage: "magnifyingglass")
            }
        }

        private var pauseButton: some View {
            Button(action: viewModel.togglePause) {
                Label(
                    viewModel.isPaused ? NSLocalizedString("Resume", comment: "Resume log auto-scroll") : NSLocalizedString("Pause", comment: "Pause log auto-scroll"),
                    systemImage: viewModel.isPaused ? "play" : "pause"
                )
            }
        }

        /// VPN4TV: the whole log as a file, as Android's Share
        /// (LogDataModel.prepareLogFile): the share sheet has Save to Files and Copy.
        private var shareButton: some View {
            LogShareButton(dataModel: viewModel.dataModel)
        }

        #if os(iOS)
            /// VPN4TV: Send to support where Android and the desktop program
            /// have it. The code comes in the page's alert, not the button's,
            /// which iOS 26 may move into the bar's overflow menu.
            private var supportButton: some View {
                Button {
                    Task { await sendToSupport() }
                } label: {
                    if sendingToSupport {
                        ProgressView()
                    } else {
                        Label("Send to Support", systemImage: "paperplane")
                    }
                }
                .disabled(sendingToSupport)
            }

            private func sendToSupport() async {
                guard !sendingToSupport else { return }
                sendingToSupport = true
                let report = await SendToSupportButton.report(environments)
                sendingToSupport = false
                viewModel.alert = SendToSupportButton.outcome(report)
            }
        #endif

        private var clearButton: some View {
            Button(role: .destructive) {
                confirmClear = true
            } label: {
                Label(NSLocalizedString("Clear Log", comment: "Clear all logs"), systemImage: "trash")
            }
        }

        #if os(iOS)
            /// What is left of the old menu: the remote servers, when there are some.
            /// UIViewRepresentable views collapse to zero size in iOS 15 toolbars,
            /// so iOS 15 has none.
            private var remoteServersMenu: some View {
                LogMenuButton(
                    remoteServers: remoteServers,
                    activeRemoteServerID: environments.remoteServer?.id,
                    onSelectLocalDevice: { environments.exitRemoteControl() },
                    onSelectRemoteServer: { server in
                        guard environments.remoteServer?.id != server.id else { return }
                        environments.enterRemoteControl(server)
                    }
                )
            }

            private func reloadRemoteServers() async {
                remoteServers = await (try? RemoteServerManager.list()) ?? []
            }
        #endif
    #endif
}

#if os(tvOS)
    /// VPN4TV: on the Apple TV, where the menu of the other platforms is not
    /// built: the level shown (warnings and errors at first, as on Android's
    /// logs screen), Clear, and Send to support, which is how a log leaves a
    /// TV.
    private struct TVLogControls: View {
        @ObservedObject var viewModel: LogViewModel

        @State private var confirmClear = false

        private var level: Int {
            viewModel.selectedLogLevel ?? LogLevel.warn.rawValue
        }

        // The level is a menu button, not segments: on tvOS a segment is chosen
        // as soon as the focus lands on it, so the way down to the buttons
        // switched the level (HIG, segmented controls › tvOS). One row now.
        var body: some View {
            HStack(spacing: 24) {
                // A menu with the level in its title: a menu-style picker shows
                // only the value («Предупреждения»), which does not say what it is.
                Menu {
                    Picker(selection: Binding(
                        get: { level },
                        set: { viewModel.selectedLogLevel = $0 }
                    )) {
                        ForEach([LogLevel.error, .warn, .info, .debug]) { level in
                            Text(verbatim: level.title).tag(level.rawValue)
                        }
                    } label: {
                        EmptyView()
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label(String(format: String(localized: "Level: %@"), LogLevel(rawValue: level)?.title ?? ""), systemImage: "line.3.horizontal.decrease")
                }
                Button(role: .destructive) {
                    confirmClear = true
                } label: {
                    Label(NSLocalizedString("Clear Log", comment: "Clear all logs"), systemImage: "trash")
                }
                SendToSupportButton()
            }
            .padding(.horizontal)
            .padding(.top, 8)
            .padding(.bottom, 24)
            .focusSection()
            .confirmationDialog("Clear the log?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Clear Log", role: .destructive) {
                    viewModel.dataModel.clearLogs()
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }
#endif

#if !os(tvOS)
    /// VPN4TV: the level shown, above the list as Android's chips («Все /
    /// Сведения / Предупреждения / Ошибки», warnings and errors first), but as a
    /// pop-up button: four Russian segments do not fit a phone's width.
    private struct LogLevelRow: View {
        @ObservedObject var viewModel: LogViewModel
        #if os(iOS)
            @Environment(\.dynamicTypeSize) private var dynamicTypeSize
        #endif

        /// «Все» is every line the core sends (trace); the others take the more
        /// severe ones with them.
        private static let levels: [LogLevel] = [.trace, .info, .warn, .error]

        private var level: Int {
            viewModel.selectedLogLevel ?? LogLevel.warn.rawValue
        }

        private var selection: Binding<Int> {
            Binding(
                get: { level },
                set: { viewModel.selectedLogLevel = $0 }
            )
        }

        private static func title(_ level: LogLevel) -> String {
            level == .trace ? String(localized: "All") : level.title
        }

        private var levelTitle: String {
            LogLevel(rawValue: level).map(Self.title) ?? ""
        }

        private var options: some View {
            ForEach(Self.levels) { level in
                Text(verbatim: Self.title(level)).tag(level.rawValue)
            }
        }

        var body: some View {
            #if os(macOS)
                Picker("Level", selection: selection) {
                    options
                }
                .pickerStyle(.menu)
                .fixedSize()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            #else
                Group {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 0) {
                            title
                            levelMenu
                        }
                    } else {
                        HStack(spacing: 8) {
                            title
                            levelMenu
                        }
                    }
                }
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 4)
            #endif
        }

        #if os(iOS)
            private var title: some View {
                Text("Level")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
            }

            /// A menu with the level as its label rather than a menu-style
            /// picker: the label wraps at the accessibility text sizes instead
            /// of being cut. Inside, the levels as a picker (checkmark on the
            /// one shown); outside, the value with the pop-up button's chevrons.
            private var levelMenu: some View {
                Menu {
                    Picker(selection: selection) {
                        options
                    } label: {
                        EmptyView()
                    }
                    .pickerStyle(.inline)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(verbatim: levelTitle)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Image(systemName: "chevron.up.chevron.down")
                            .imageScale(.small)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(Text("Level"))
                .accessibilityValue(Text(verbatim: levelTitle))
            }
        #endif
    }

    #if canImport(UIKit)
        private struct LogMenuButton: UIViewRepresentable {
            let remoteServers: [RemoteServer]
            let activeRemoteServerID: Int64?
            let onSelectLocalDevice: () -> Void
            let onSelectRemoteServer: (RemoteServer) -> Void
            @Environment(\.colorScheme) private var colorScheme

            func makeUIView(context _: Context) -> UIButton {
                let button = UIButton(type: .system)
                let config = UIImage.SymbolConfiguration(scale: .large)
                // VPN4TV: a symbol of what the menu is (remote control), not a
                // circled one, and its name for VoiceOver: a symbol alone said
                // «Три горизонтальные линии в круге» (HIG, toolbars; iPhone Duo:
                // every bar item titled).
                button.setImage(UIImage(systemName: "antenna.radiowaves.left.and.right", withConfiguration: config), for: .normal)
                button.accessibilityLabel = NSLocalizedString("Remote Control", comment: "")
                if #available(iOS 26.0, *) {
                    button.tintColor = colorScheme == .dark ? .white : .black
                }
                button.showsMenuAsPrimaryAction = true
                button.menu = createMenu()
                button.setContentHuggingPriority(.required, for: .horizontal)
                button.setContentCompressionResistancePriority(.required, for: .horizontal)
                return button
            }

            func updateUIView(_ uiView: UIButton, context _: Context) {
                uiView.menu = createMenu()
                if #available(iOS 17.0, *) {
                    uiView.tintColor = colorScheme == .dark ? .white : .black
                }
            }

            /// VPN4TV: 44 × 44 pt to tap, as the bar's own buttons (HIG,
            /// buttons): the symbol alone made it 26 pt wide.
            @available(iOS 16.0, *)
            func sizeThatFits(_: ProposedViewSize, uiView: UIButton, context _: Context) -> CGSize? {
                let size = uiView.intrinsicContentSize
                return CGSize(width: max(44, size.width), height: max(44, size.height))
            }

            /// VPN4TV: the level, Save and Clear left this menu for the row above
            /// the list and the bar's own buttons; the remote servers stay.
            private func createMenu() -> UIMenu {
                let remoteControlActions = [
                    UIAction(
                        title: NSLocalizedString("Local Device", comment: ""),
                        state: activeRemoteServerID == nil ? .on : .off
                    ) { _ in
                        onSelectLocalDevice()
                    },
                ] + remoteServers.map { server in
                    UIAction(
                        title: server.displayName,
                        state: server.id == activeRemoteServerID ? .on : .off
                    ) { _ in
                        onSelectRemoteServer(server)
                    }
                }

                return UIMenu(children: [UIMenu(
                    title: NSLocalizedString("Remote Control", comment: ""),
                    options: .displayInline,
                    children: remoteControlActions
                )])
            }
        }
    #endif

    #if os(macOS)
        /// macOS: what its share picker lacks.
        private struct LogSaveMenu: View {
            let dataModel: LogDataModel

            var body: some View {
                Menu {
                    Button {
                        dataModel.copyToClipboard()
                    } label: {
                        Label("To Clipboard", systemImage: "doc.on.clipboard")
                    }
                    Button {
                        dataModel.prepareLogFile(export: true)
                    } label: {
                        Label("To File", systemImage: "arrow.down.doc")
                    }
                } label: {
                    Label("Save", systemImage: "square.and.arrow.down")
                }
            }
        }
    #endif
#endif

#if os(iOS)
    /// VPN4TV: the log while the VPN is off, with the next step as a button
    /// (HIG, writing: an empty screen says what people can do, with a button
    /// to do it): Connect, here, as Home's own Connect; once the tunnel is up
    /// the log streams in. Before the VPN is allowed or without a key,
    /// Connect takes Home's way (VPN4TVHomeRouter: the permission, the bot).
    private struct LogDisconnectedContent: View {
        @EnvironmentObject private var environments: ExtensionEnvironments

        var body: some View {
            if environments.extensionProfileLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let profile = environments.extensionProfile {
                LogTunnelStateContent(profile: profile)
            } else {
                LogConnectEmptyState(canStart: true, willStart: nil, didFail: nil)
            }
        }
    }

    /// Follows the tunnel: Connect while it is off, a spinner while it comes
    /// up or the log is on its way; the command client is asked to connect
    /// once it is up, as Home does. A start from this Connect is felt when it
    /// ends (VPN4TVHaptics), as one from Home's.
    private struct LogTunnelStateContent: View {
        @EnvironmentObject private var environments: ExtensionEnvironments
        @ObservedObject var profile: ExtensionProfile
        @State private var startPending = false
        @State private var haptic = VPN4TVHapticTrigger()

        var body: some View {
            Group {
                if profile.status.isConnected {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    // Off as Home's Connect is while the configuration is not
                    // usable (invalid: removed in Settings › VPN, until the
                    // app reads it again).
                    LogConnectEmptyState(canStart: profile.status == .disconnected) {
                        startPending = true
                    } didFail: {
                        // Before the status told it.
                        if startPending {
                            haptic.play(.error)
                        }
                        startPending = false
                    }
                }
            }
            .onAppear {
                environments.connect()
            }
            .onChangeCompat(of: profile.status) { status in
                if status.isConnectedStrict {
                    environments.connect()
                }
                if status == .connected, startPending {
                    startPending = false
                    haptic.play(.success)
                } else if status == .disconnected, startPending {
                    startPending = false
                    haptic.play(.error)
                }
            }
            .vpn4tvHaptics(haptic)
        }
    }

    /// «Журнал пуст», «Подключите VPN, чтобы видеть журнал» and Connect.
    /// `willStart` hears a start about to be made, `didFail` one that failed
    /// at once; nil: no VPN configuration yet, and Home asks for it.
    private struct LogConnectEmptyState: View {
        @EnvironmentObject private var environments: ExtensionEnvironments
        @Environment(\.selection) private var selection
        /// VPN4TV: this window's Home (MainView's router).
        @Environment(\.vpn4tvHomeRouter) private var homeRouter
        /// VPN4TV: the log in its own window, which has no Home.
        @Environment(\.vpn4tvLogWindow) private var isLogWindow
        @State private var starting = false
        @State private var alert: AlertState?
        let canStart: Bool
        let willStart: (() -> Void)?
        let didFail: (() -> Void)?

        /// Connect would need Home (no key, or the VPN not allowed yet).
        private var needsHome: Bool {
            willStart == nil || environments.emptyProfiles
        }

        var body: some View {
            VPN4TVEmptyState("The Log Is Empty", systemImage: "list.bullet.rectangle", description: "Connect the VPN to see the log.") {
                // VPN4TV: in the log's own window only where it connects
                // here: Home, which asks for a key or the permission, is in
                // the other window.
                if !(isLogWindow && needsHome) {
                    // As Home's Connect: the brand colour, white on it.
                    Button {
                        Task { await connect() }
                    } label: {
                        HStack(spacing: 8) {
                            if starting {
                                ProgressView()
                            }
                            Text("Connect")
                        }
                        .font(.headline)
                        .frame(minWidth: 160)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.vpn4tvBrand)
                    .controlSize(.large)
                    .disabled(starting || !canStart)
                }
            }
            .alert($alert)
        }

        private func connect() async {
            guard let profile = environments.extensionProfile, let willStart, !environments.emptyProfiles else {
                // No key, or the VPN not allowed yet: Home asks for what is
                // missing, as a press of its own Connect does.
                selection.wrappedValue = .dashboard
                (homeRouter ?? .shared).open(.connect)
                return
            }
            guard profile.status == .disconnected, !starting else { return }
            starting = true
            defer { starting = false }
            willStart()
            do {
                try await profile.start()
                // As Home: a start whose status never moved came to nothing.
                try? await Task.sleep(nanoseconds: 3 * NSEC_PER_SEC)
                if profile.status == .disconnected {
                    didFail?()
                }
            } catch {
                didFail?()
                alert = AlertState(action: "start service", error: error)
            }
        }
    }
#endif

private struct LogContentInnerView: View {
    @EnvironmentObject private var environments: ExtensionEnvironments
    @ObservedObject var dataModel: LogDataModel
    @ObservedObject var viewModel: LogViewModel
    @Environment(\.colorScheme) private var colorScheme
    private let logFont = Font.system(.caption2, design: .monospaced)

    var body: some View {
        if Variant.screenshotMode {
            previewContent
        } else if dataModel.isEmpty {
            emptyContent
        } else if dataModel.visibleLogs.isEmpty {
            emptyContent
        } else {
            logScrollView
        }
    }

    private var previewContent: some View {
        let logList = [
            "(packet-tunnel) log server started",
            "INFO[0000] router: updated default interface en0, index 11",
            "inbound/tun[0]: started at utun3",
            "sing-box started (1.666s)",
        ]
        #if os(tvOS)
            return ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(logList.indices, id: \.self) { index in
                        Text(contrastAdjustedText(for: logList[index]))
                            .font(logFont)
                            .focusable()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding()
            }
            .focusEffectDisabled()
            .focusSection()
        #else
            let previewLogs = logList.map { message in
                LogEntry(level: 4, message: message)
            }
            return LogTextView(
                logs: previewLogs,
                font: logFont,
                shouldAutoScroll: false,
                searchText: ""
            )
        #endif
    }

    /// VPN4TV: as Android's log screen: connected with nothing at the level
    /// shown, or not connected. On the iPhone and the iPad, not connected
    /// gets Connect (LogDisconnectedContent).
    @ViewBuilder
    private var emptyContent: some View {
        #if os(iOS)
            if !dataModel.isConnected, environments.remoteServer == nil {
                LogDisconnectedContent()
            } else {
                emptyText
            }
        #else
            emptyText
        #endif
    }

    private var emptyText: some View {
        Group {
            if dataModel.isConnected {
                if dataModel.initialLogsReceived {
                    // The search hides lines that are there: say so, as Android does.
                    if !viewModel.searchText.isEmpty, dataModel.levelHasLines {
                        Text("Nothing Found")
                    } else {
                        Text("No Entries at This Level Yet")
                    }
                } else {
                    ProgressView()
                }
            } else if environments.remoteServer != nil {
                Text("Connecting…").onAppear {
                    environments.connect()
                }
            } else {
                Text("Connect the VPN to see the log.").onAppear {
                    environments.connect()
                }
            }
        }
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var logScrollView: some View {
        #if os(tvOS)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(dataModel.visibleLogs) { logEntry in
                            Text(highlightedText(for: logEntry.message))
                                .font(logFont)
                                .focusable()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding()
                }
                .focusEffectDisabled()
                .focusSection()
                .onAppear {
                    scrollToLastEntry(reader)
                }
                .onChangeCompat(of: dataModel.visibleLogs.count) { _ in
                    if !viewModel.isPaused {
                        scrollToLastEntry(reader)
                    }
                }
            }
        #else
            LogTextView(
                logs: dataModel.visibleLogs,
                font: logFont,
                shouldAutoScroll: !viewModel.isPaused,
                searchText: viewModel.searchText
            )
        #endif
    }

    #if os(tvOS)
        private func contrastAdjustedText(for message: String) -> AttributedString {
            var attributedString = ANSIColors.parseAnsiString(message)
            let backgroundColor: UIColor = colorScheme == .dark ? .black : .white

            for run in attributedString.runs {
                if let fgColor = run.foregroundColor {
                    let uiColor = UIColor(fgColor)
                    let adjusted = uiColor.adjustedForContrast(against: backgroundColor)
                    attributedString[run.range].foregroundColor = Color(adjusted)
                }
            }

            return attributedString
        }

        private func highlightedText(for message: String) -> AttributedString {
            var attributedString = contrastAdjustedText(for: message)

            if !viewModel.searchText.isEmpty {
                let searchText = viewModel.searchText
                let messageString = String(attributedString.characters)
                var searchRange = messageString.startIndex ..< messageString.endIndex

                while let range = messageString.range(of: searchText, range: searchRange) {
                    if let attributedRange = Range<AttributedString.Index>(range, in: attributedString) {
                        attributedString[attributedRange].backgroundColor = .yellow
                        // VPN4TV: dark text on the yellow mark, as on the
                        // iPhone: the light text of the dark appearance read
                        // 1.4:1 on it.
                        attributedString[attributedRange].foregroundColor = .black
                    }
                    searchRange = range.upperBound ..< messageString.endIndex
                }
            }

            return attributedString
        }
    #endif

    #if os(tvOS)
        private func scrollToLastEntry(_ reader: ScrollViewProxy) {
            guard let lastEntry = dataModel.visibleLogs.last else { return }
            withAnimation {
                reader.scrollTo(lastEntry.id, anchor: .bottom)
            }
        }
    #endif
}

#if !os(tvOS)
    private extension View {
        func applySearchable(text: Binding<String>, isSearching: Binding<Bool>, shouldShow: Bool) -> some View {
            if #available(iOS 17.0, macOS 14.0, *) {
                if shouldShow {
                    return AnyView(searchable(text: text, isPresented: isSearching))
                } else {
                    return AnyView(self)
                }
            } else {
                return AnyView(searchable(text: text))
            }
        }
    }

    /// Observes the data model directly: presentation state (`showFileExporter`,
    /// `logFileURL`) lives on `LogDataModel`, which the surrounding view does not
    /// observe, so closure-based bindings would only pick up changes on the next
    /// unrelated re-render — leaving the exporter/share sheet stuck until then.
    private struct LogExportView: View {
        @ObservedObject var dataModel: LogDataModel
        @Binding var alert: AlertState?
        @State private var showShareSheet = false

        var body: some View {
            Color.clear
                .fileExporter(
                    isPresented: $dataModel.showFileExporter,
                    document: dataModel.logFileURL.map { LogTextDocument(url: $0) },
                    contentType: .plainText,
                    defaultFilename: dataModel.logFileURL?.lastPathComponent ?? "vpn4tv-log.txt"
                ) { result in
                    dataModel.cleanupLogFile()
                    dataModel.logFileURL = nil
                    if case let .failure(error) = result {
                        alert = AlertState(action: "export log file", error: error)
                    }
                }
                .sheet(isPresented: $showShareSheet) {
                    if let url = dataModel.logFileURL {
                        #if os(iOS)
                            ShareViewController(activityItems: [url]) {
                                showShareSheet = false
                            }
                        #elseif os(macOS)
                            ShareView(items: [url], alert: $alert)
                        #endif
                    }
                }
                .onChange(of: dataModel.logFileURL) { newValue in
                    if newValue != nil, !dataModel.showFileExporter {
                        showShareSheet = true
                    }
                }
                .onChange(of: showShareSheet) { newValue in
                    if !newValue {
                        dataModel.cleanupLogFile()
                        dataModel.logFileURL = nil
                    }
                }
        }
    }

    private struct LogTextDocument: FileDocument {
        static var readableContentTypes: [UTType] {
            [.plainText]
        }

        private let url: URL

        init(url: URL) {
            self.url = url
        }

        init(configuration: ReadConfiguration) throws {
            guard let data = configuration.file.regularFileContents else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try data.write(to: tempURL)
            url = tempURL
        }

        func fileWrapper(configuration _: WriteConfiguration) throws -> FileWrapper {
            try FileWrapper(url: url)
        }
    }

    #if os(iOS)
        private struct ShareViewController: UIViewControllerRepresentable {
            let activityItems: [Any]
            /// Closes the sheet that holds it once the share is done or cancelled.
            var onComplete: () -> Void = {}

            func makeUIViewController(context _: Context) -> UIActivityViewController {
                let controller = UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
                // Called also when one way of sharing is cancelled (a mail or
                // Files window closed) while the sheet stays for another: close
                // only when something was done or the sheet itself was closed.
                controller.completionWithItemsHandler = { activityType, completed, _, _ in
                    if completed || activityType == nil {
                        onComplete()
                    }
                }
                return controller
            }

            func updateUIViewController(_: UIActivityViewController, context _: Context) {}
        }

    #elseif os(macOS)
        private struct ShareView: NSViewRepresentable {
            let items: [Any]
            @Binding var alert: AlertState?

            func makeNSView(context _: Context) -> NSView {
                NSView()
            }

            func updateNSView(_ nsView: NSView, context: Context) {
                // updateNSView re-runs whenever the observed data model publishes;
                // the picker must only be presented once per sheet appearance.
                guard !context.coordinator.didShowPicker else { return }
                context.coordinator.didShowPicker = true
                let picker = NSSharingServicePicker(items: items)
                DispatchQueue.main.async {
                    picker.show(relativeTo: .zero, of: nsView, preferredEdge: .minY)
                }
            }

            func makeCoordinator() -> Coordinator {
                Coordinator()
            }

            final class Coordinator {
                var didShowPicker = false
            }
        }
    #endif
#endif

#if !os(tvOS)
    /// VPN4TV: Share as its own view, so it follows the log (off while there
    /// are no lines, as Android's).
    private struct LogShareButton: View {
        @ObservedObject var dataModel: LogDataModel

        var body: some View {
            Button {
                dataModel.prepareLogFile()
            } label: {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            .disabled(!dataModel.hasLines)
        }
    }
#endif
