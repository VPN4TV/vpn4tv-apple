import Combine
import Foundation
import Libbox
import SwiftUI
#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

public struct AlertState: Equatable {
    public var title: String
    public var message: String
    public var primaryButton: ButtonState?
    public var secondaryButton: ButtonState?
    public var onDismiss: (() -> Void)?
    /// VPN4TV: a failure support may have to look at: the alert offers to send
    /// a report, which begins with these words.
    public var reported: String?

    public struct ButtonState: Equatable {
        public var label: String
        public var role: ButtonRole?
        public var action: (() -> Void)?

        public init(label: String, role: ButtonRole? = nil, action: (() -> Void)? = nil) {
            self.label = label
            self.role = role
            self.action = action
        }

        public static func == (lhs: ButtonState, rhs: ButtonState) -> Bool {
            lhs.label == rhs.label && lhs.role == rhs.role
        }

        public static func `default`(_ label: String, action: (() -> Void)? = nil) -> ButtonState {
            ButtonState(label: label, action: action)
        }

        public static func cancel(_ label: String = String(localized: "Cancel"), action: (() -> Void)? = nil) -> ButtonState {
            ButtonState(label: label, role: .cancel, action: action)
        }

        public static func destructive(_ label: String, action: (() -> Void)? = nil) -> ButtonState {
            ButtonState(label: label, role: .destructive, action: action)
        }
    }

    /// VPN4TV: what failed, as the alert's title, for every action a person
    /// can reach on the iPhone, the iPad, the Apple TV and the Mac (HIG,
    /// alerts: a title that says what happened, short; here «Не удалось …»),
    /// so the message is only the reason. Upstream's actions that only a
    /// jailbreak or a debug build reach, or no screen of VPN4TV any more, have
    /// none: init(action:error:) gives them the general title.
    private static func localizedFailure(_ action: String) -> String? {
        switch action {
        case "start service": return String(localized: "Couldn't Connect")
        case "stop service": return String(localized: "Couldn't Disconnect")
        case "reload service": return String(localized: "Couldn't Apply the Change to the VPN")
        case "restart service": return String(localized: "Couldn't Restart the VPN")
        case "save tunnel settings": return String(localized: "Couldn't Save the Settings")
        case "update subscription", "update remote profile": return String(localized: "Couldn't Update the Key")
        case "install network extension": return String(localized: "Couldn't Allow the VPN")
        case "import profile", "import profile from URL", "create profile": return String(localized: "Couldn't Add the Key")
        case "parse remote profile import link": return String(localized: "Couldn't Open the Link")
        case "read imported profile file": return String(localized: "Couldn't Read the File")
        case "delete profile": return String(localized: "Couldn't Delete the Key")
        case "rename profile": return String(localized: "Couldn't Rename the Key")
        case "select outbound": return String(localized: "Couldn't Select the Server")
        case "run URL test": return String(localized: "Couldn't Test the Servers")
        case "reset on-demand rules": return String(localized: "Couldn't Reset the Rules")
        case "update on-demand rules": return String(localized: "Couldn't Change Auto-Connect")
        case "prepare log file": return String(localized: "Couldn't Prepare the Log")
        case "save crash report", "save OOM report": return String(localized: "Couldn't Save the Report")
        case "export crash reports", "export OOM report": return String(localized: "Couldn't Share the Report")
        case "connect to device": return String(localized: "Couldn't Connect to the Device")
        case "export report": return String(localized: "Couldn't Send the Report")
        case "stop service before destroying working directory", "destroy working directory": return String(localized: "Couldn't Clear Core Data")
        case "open working directory in Files": return String(localized: "Couldn't Open in Files")
        case "notify Files app about working directory changes": return String(localized: "Couldn't Update the Folder in Files")
        // The Mac's own: the Connections and Groups pages, the log's Save,
        // the key list, updates, Settings › App (the helper service's install
        // and uninstall come through MacAppView's actionName).
        case "close all connections": return String(localized: "Couldn't Close the Connections")
        case "close connection": return String(localized: "Couldn't Close the Connection")
        case "update group expansion": return String(localized: "Couldn't Collapse or Expand the Group")
        case "load profile list": return String(localized: "Couldn't Load the Key List")
        case "export log file": return String(localized: "Couldn't Save the Log")
        case "check for update": return String(localized: "Couldn't Check for Updates")
        case "install update": return String(localized: "Couldn't Install the Update")
        case "install system extension": return String(localized: "Couldn't Install the System Extension")
        case "update system extension": return String(localized: "Couldn't Update the System Extension")
        case "uninstall system extension": return String(localized: "Couldn't Uninstall the System Extension")
        case "install helper service": return String(localized: "Couldn't Install the Helper Service")
        case "update helper service": return String(localized: "Couldn't Update the Helper Service")
        case "uninstall helper service": return String(localized: "Couldn't Uninstall the Helper Service")
        case "update login items": return String(localized: "Couldn't Change Start at Login")
        default: return nil
        }
    }

    private static func copyErrorMessage(_ text: String) {
        #if canImport(UIKit) && !os(tvOS)
            UIPasteboard.general.string = text
        #elseif canImport(AppKit)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        #endif
    }

    private static var supportsErrorCopy: Bool {
        #if canImport(UIKit) && !os(tvOS)
            true
        #elseif canImport(AppKit)
            true
        #else
            false
        #endif
    }

    /// An action's failure: its title (localizedFailure) over the error. One
    /// without a title of its own gets the general «Не удалось выполнить
    /// действие»: the action's English name never reaches the screen, only
    /// what Copy takes, for support.
    public init(action: String, error: Error, dismiss: (() -> Void)? = nil) {
        let normalizedAction = action.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if let failure = Self.localizedFailure(normalizedAction) {
            self.init(errorTitle: failure, message: description, dismiss: dismiss)
        } else {
            self.init(
                errorTitle: String(localized: "The operation failed"),
                message: description,
                copiedDetail: normalizedAction.isEmpty ? nil : normalizedAction,
                dismiss: dismiss
            )
        }
        reported = "\(normalizedAction): \(description)"
    }

    public init(errorMessage: String, dismiss: (() -> Void)? = nil) {
        self.init(errorTitle: String(localized: "Error"), message: errorMessage, dismiss: dismiss)
    }

    /// VPN4TV: an error alert titled with what happened, its message why or
    /// what to do (HIG, alerts), either may be all there is. Copy takes both,
    /// the title first, so support gets the whole text.
    public init(errorTitle: String, message: String, dismiss: (() -> Void)? = nil) {
        self.init(errorTitle: errorTitle, message: message, copiedDetail: nil, dismiss: dismiss)
    }

    /// `copiedDetail`: for support only, in what Copy takes after the title,
    /// in brackets, never on screen.
    private init(errorTitle: String, message: String, copiedDetail: String?, dismiss: (() -> Void)?) {
        title = errorTitle
        self.message = message
        if Self.supportsErrorCopy {
            let head = copiedDetail.map { "\(errorTitle) (\($0))" } ?? errorTitle
            let copied = message.isEmpty ? head : "\(head)\n\(message)"
            primaryButton = .default(String(localized: "Copy")) {
                Self.copyErrorMessage(copied)
            }
            secondaryButton = .default(String(localized: "OK"), action: dismiss)
        } else {
            primaryButton = .default(String(localized: "OK"), action: dismiss)
            secondaryButton = nil
        }
        onDismiss = nil
    }

    public init(title: String, message: String, dismissButton: ButtonState? = nil) {
        self.title = title
        self.message = message
        primaryButton = dismissButton ?? .default(String(localized: "OK"))
        secondaryButton = nil
        onDismiss = nil
    }

    public init(title: String, message: String, primaryButton: ButtonState, secondaryButton: ButtonState) {
        self.title = title
        self.message = message
        self.primaryButton = primaryButton
        self.secondaryButton = secondaryButton
        onDismiss = nil
    }

    public init(title: String, message: String, primaryButton: ButtonState, secondaryButton: ButtonState, onDismiss: @escaping () -> Void) {
        self.title = title
        self.message = message
        self.primaryButton = primaryButton
        self.secondaryButton = secondaryButton
        self.onDismiss = onDismiss
    }

    public static func == (lhs: AlertState, rhs: AlertState) -> Bool {
        lhs.title == rhs.title && lhs.message == rhs.message &&
            lhs.primaryButton == rhs.primaryButton && lhs.secondaryButton == rhs.secondaryButton
    }
}

public extension EnvironmentValues {
    private struct ReportErrorKey: EnvironmentKey {
        static let defaultValue: (@MainActor (String) async -> AlertState)? = nil
    }

    /// VPN4TV: sends a report about an error on the screen to support and says
    /// what came of it (SendToSupportButton). Set at the root of the app.
    var reportError: (@MainActor (String) async -> AlertState)? {
        get { self[ReportErrorKey.self] }
        set { self[ReportErrorKey.self] = newValue }
    }
}

public extension View {
    func alert(_ binding: Binding<AlertState?>) -> some View {
        modifier(AlertModifier(state: binding))
    }
}

private struct AlertModifier: ViewModifier {
    @Binding var state: AlertState?
    @Environment(\.reportError) private var reportError
    @State private var isReporting = false

    func body(content: Content) -> some View {
        content
            .alert(
                state?.title ?? "",
                isPresented: Binding(
                    get: { state != nil },
                    set: { newValue, _ in
                        if !newValue {
                            state?.onDismiss?()
                            state = nil
                        }
                    }
                ),
                presenting: state
            ) { alertState in
                if let secondary = alertState.secondaryButton {
                    Button(role: alertState.primaryButton?.role) {
                        alertState.primaryButton?.action?()
                    } label: {
                        Text(alertState.primaryButton?.label ?? "OK")
                    }
                    reportButton(alertState)
                    Button(role: secondary.role) {
                        secondary.action?()
                    } label: {
                        Text(secondary.label)
                    }
                } else if let primary = alertState.primaryButton {
                    Button(role: primary.role) {
                        primary.action?()
                    } label: {
                        Text(primary.label)
                    }
                    reportButton(alertState)
                }
            } message: { alertState in
                Text(alertState.message)
            }
            // VPN4TV: gathering and sending take a few seconds.
            .overlay(alignment: .bottom) {
                if isReporting {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Sending…")
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 24)
                    .allowsHitTesting(false)
                }
            }
    }

    /// VPN4TV: the report right where the error is, not by way of the settings;
    /// its code comes in the next alert, in the same place.
    @ViewBuilder private func reportButton(_ alertState: AlertState) -> some View {
        if let reportError, let words = alertState.reported {
            Button("Send to Support") {
                Task {
                    isReporting = true
                    let outcome = await reportError(words)
                    isReporting = false
                    state = outcome
                }
            }
        }
    }
}

public struct ImportRemoteProfileRequest: Hashable, Identifiable {
    public var id: String {
        url
    }

    public let name: String
    public let url: String

    public init(name: String, url: String) {
        self.name = name
        self.url = url
    }
}

@MainActor
public class ExtensionEnvironments: ObservableObject {
    @Published public var commandClient = CommandClient([.log, .status, .groups, .clashMode])
    public let crashReportManager = CrashReportManager()
    public let oomReportManager = OOMReportManager()

    @Published public var extensionProfileLoading = true
    @Published public var extensionProfile: ExtensionProfile?
    @Published public var emptyProfiles = false
    @Published public var pendingImportRemoteProfile: ImportRemoteProfileRequest?
    @Published public var remoteServer: RemoteServer?
    /// Set when a remote control session fails: the session is already torn down
    /// (back to local device), and the UI should surface this alert once.
    @Published public var remoteControlAlert: AlertState?
    private var remoteSessionHadConnected = false
    private var remoteSessionConnectedAt: Date?
    private var remoteReconnectAttempts = 0
    private var remoteReconnectPending = false
    #if canImport(UIKit)
        private var isInBackground = false
        /// VPN4TV: bumped on every move to the background: a self-check that
        /// saw one decides nothing (runSelfChecks).
        private var backgroundEntries = 0
    #endif
    /// VPN4TV: the post-connect self-checks run from here, for the life of the
    /// app, whatever started the tunnel (Home, Control Center, on-demand,
    /// Shortcuts), once per connection: not again after a reload (reasserting).
    private var statusObservation: AnyCancellable?
    private var selfCheckedConnection: Date?
    #if os(iOS)
        /// VPN4TV: the widgets follow the tunnel's status while the app runs
        /// (VPN4TVWidgetState); the tunnel reloads them itself when it starts
        /// or stops.
        private var widgetStatusObservation: AnyCancellable?
    #elseif os(tvOS)
        /// VPN4TV: the Top Shelf's row says whether the VPN is on
        /// (VPN4TVTopShelf).
        private var topShelfStatusObservation: AnyCancellable?
    #endif

    /// A dropped session gets this many silent reconnect attempts before the
    /// failure is surfaced. The counter resets once a connection survives
    /// `remoteStableConnectionInterval`, so only rapid connect-drop loops
    /// exhaust it.
    private static let maxRemoteReconnectAttempts = 3
    private static let remoteStableConnectionInterval: TimeInterval = 5

    public var logSearchText = ""
    public var connectionSearchText = ""

    public let profileUpdate = ObjectWillChangePublisher()
    public let selectedProfileUpdate = ObjectWillChangePublisher()
    public let openSettings = ObjectWillChangePublisher()
    private var cancellables = Set<AnyCancellable>()

    public init() {
        ReportState.begin()
        crashReportManager.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        oomReportManager.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        commandClient.$isConnected
            .sink { [weak self] isConnected in
                guard isConnected else { return }
                Task { @MainActor [weak self] in
                    guard let self, remoteServer != nil else { return }
                    remoteSessionHadConnected = true
                    remoteSessionConnectedAt = Date()
                }
            }
            .store(in: &cancellables)
        commandClient.$lastError
            .sink { [weak self] error in
                guard let error else { return }
                Task { @MainActor [weak self] in
                    self?.handleRemoteControlError(error)
                }
            }
            .store(in: &cancellables)
        $extensionProfile
            .sink { [weak self] profile in
                Task { @MainActor [weak self] in
                    self?.observeStatus(profile)
                }
            }
            .store(in: &cancellables)
        #if os(iOS) || os(tvOS)
            // VPN4TV: the server the widgets and the quick actions show (the
            // Top Shelf on the TV), from the running core's groups.
            commandClient.$groups
                .sink { [weak self] groups in
                    Task { @MainActor [weak self] in
                        self?.recordServer(groups)
                    }
                }
                .store(in: &cancellables)
        #endif
        #if canImport(UIKit)
            NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
                .sink { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.isInBackground = true
                        self?.backgroundEntries += 1
                    }
                }
                .store(in: &cancellables)
            NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
                .sink { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.handleEnterForeground()
                    }
                }
                .store(in: &cancellables)
        #endif
        if Variant.screenshotMode {
            extensionProfileLoading = false
            extensionProfile = .mock
            commandClient.setupMockData()
        }
    }

    public func postReload() {
        Task {
            await restoreRemoteControl()
            await reload()
            await crashReportManager.refresh()
            await oomReportManager.refresh()
            await uploadReports()
        }
    }

    /// VPN4TV: what the refreshes archived goes to bell (ReportUploader), at
    /// every launch and return to the foreground. With the tunnel down, a
    /// session the extension did not end becomes an exit-unclean report: a
    /// marker refreshed in the last 75 s may still belong to a live extension
    /// (it samples every 30 s). The macOS system extension keeps its reports in
    /// its own home and sends them itself: only the app's are found here.
    private func uploadReports() async {
        if Variant.screenshotMode {
            return
        }
        let tunnelDown = extensionProfile.map { $0.status == .disconnected || $0.status == .invalid } ?? true
        await BlockingIO.run {
            if tunnelDown {
                SessionMarker.claimLeftover(in: FilePath.workingDirectory, quietFor: 75)
            }
            ReportUploader.uploadPending()
            ReportUploader.sendKept()
        }
        #if os(macOS)
            // VPN4TV: the choice of programs made in the former program for the Mac.
            await PerApp.takeOver()
        #endif
        // VPN4TV: the list of more doors to our server is to be there on the day it is needed.
        await Mirrors.shared.refreshWeekly()
    }

    private var remoteControlRestored = false
    private func restoreRemoteControl() async {
        // Remote control is not available on tvOS.
        #if !os(tvOS)
            if Variant.screenshotMode {
                return
            }
            guard !remoteControlRestored else { return }
            remoteControlRestored = true
            let serverID = await SharedPreferences.activeRemoteServerID.get()
            guard serverID != 0, remoteServer == nil else { return }
            guard let server = try? await RemoteServerManager.get(serverID) else {
                await SharedPreferences.activeRemoteServerID.set(0)
                return
            }
            enterRemoteControl(server)
        #endif
    }

    public func reload() async {
        if Variant.screenshotMode {
            return
        }
        if let newProfile = try? await ExtensionProfile.load() {
            if extensionProfile == nil || extensionProfile?.status == .invalid {
                newProfile.register()
                extensionProfile = newProfile
                extensionProfileLoading = false
            }
        } else {
            extensionProfile = nil
            extensionProfileLoading = false
        }
    }

    /// VPN4TV: after the selection changed or a profile came in (the Home
    /// picker, LAN or paste import, a deep link, onboarding): a connected tunnel
    /// switches to it at once, a stopped one gets fresh saved start options for
    /// a start by the system (ExtensionProfile.applyProfileChange).
    public func applySelectedProfile() async throws {
        try await extensionProfile?.applyProfileChange()
    }

    /// VPN4TV: the last profile was deleted (the Keys screen): a running
    /// tunnel stops, having nothing to reload to, and the saved start options
    /// go with it.
    public func applyNoProfile() async throws {
        ExtensionProfile.dropStartOptionsSnapshot()
        if let extensionProfile, extensionProfile.status.isConnected {
            try await extensionProfile.stop()
        }
    }

    /// VPN4TV: the FakeDNS and dns-ru self-checks arm when the tunnel turns
    /// connected (also when the app opens onto a running one).
    private func observeStatus(_ profile: ExtensionProfile?) {
        guard !Variant.screenshotMode else { return }
        statusObservation = profile?.$status
            .sink { [weak self] status in
                guard status == .connected else { return }
                // Once the observer has stored the status with its connected date.
                Task { @MainActor [weak self] in
                    self?.runSelfChecks()
                }
            }
        #if os(iOS)
            widgetStatusObservation = profile?.$status
                .removeDuplicates()
                .sink { _ in
                    VPN4TVWidgetState.reloadWidgets()
                }
        #elseif os(tvOS)
            topShelfStatusObservation = profile?.$status
                .removeDuplicates()
                .sink { status in
                    Task { @MainActor in
                        VPN4TVTopShelf.recordStatus(status)
                    }
                }
        #endif
    }

    #if os(iOS) || os(tvOS)
        /// VPN4TV: the server of this device's tunnel, as Home names it
        /// (VPN4TVHomeView.serverGroup, serverLabel): not a remote device's,
        /// and only while the tunnel is up, whose groups these are. The
        /// widgets' record on the iPhone and the iPad, the Top Shelf's on the
        /// TV (each does nothing on the other).
        private func recordServer(_ groups: [LibboxOutboundGroup]?) {
            guard let groups, !groups.isEmpty, remoteServer == nil,
                  extensionProfile?.status.isConnectedStrict == true
            else {
                return
            }
            guard let selector = groups.first(where: { $0.type == "selector" && $0.selectable })
                ?? groups.first(where: { $0.selectable }),
                !selector.selected.isEmpty
            else {
                return
            }
            var pick: String?
            if selector.selected == VPN4TVWidgetState.autoTag,
               let auto = groups.first(where: { $0.tag == VPN4TVWidgetState.autoTag }),
               !auto.selected.isEmpty
            {
                pick = auto.selected
            }
            VPN4TVWidgetState.recordServer(selected: selector.selected, autoPick: pick)
            VPN4TVTopShelf.recordServer(selected: selector.selected, autoPick: pick)
        }
    #endif

    private func runSelfChecks() {
        guard let profile = extensionProfile, profile.status == .connected else { return }
        #if canImport(UIKit)
            // The app is about to be suspended: its probes would fail for that
            // alone. The next foreground runs them.
            guard !isInBackground else { return }
            let entries = backgroundEntries
            let interrupted: @MainActor () -> Bool = { [weak self] in
                guard let self else { return true }
                return isInBackground || backgroundEntries != entries
            }
        #else
            let interrupted: @MainActor () -> Bool = { false }
        #endif
        // Once per connected date: a reload (reasserting back to connected) is
        // not a new connection.
        let connection = profile.connectedDate ?? .distantPast
        guard connection != selfCheckedConnection else { return }
        selfCheckedConnection = connection
        FakeDnsHealthCheck.runIfNeeded(profile, interrupted: interrupted)
        RussiaDirectDnsCheck.runIfNeeded(profile, interrupted: interrupted)
    }

    /// Whether a service daemon (local extension or remote server) is available
    /// for command client calls.
    public var serviceAvailable: Bool {
        if remoteServer != nil {
            return true
        }
        return extensionProfile?.status.isConnectedStrict == true
    }

    public func connect() {
        if Variant.screenshotMode {
            return
        }
        if remoteServer != nil {
            if !commandClient.isConnected {
                commandClient.connect()
            }
            return
        }
        guard let profile = extensionProfile else {
            return
        }
        if profile.status.isConnected, !commandClient.isConnected {
            commandClient.connect()
        }
    }

    public func enterRemoteControl(_ server: RemoteServer) {
        CommandTarget.setRemoteServer(server)
        remoteServer = server
        resetRemoteSessionState()
        commandClient.disconnect()
        commandClient.lastError = nil
        commandClient.connect()
        Task {
            await SharedPreferences.activeRemoteServerID.set(server.mustID)
        }
    }

    public func exitRemoteControl() {
        guard remoteServer != nil else {
            return
        }
        CommandTarget.setRemoteServer(nil)
        remoteServer = nil
        resetRemoteSessionState()
        commandClient.disconnect()
        commandClient.lastError = nil
        connect()
        Task {
            await SharedPreferences.activeRemoteServerID.set(0)
        }
    }

    private func resetRemoteSessionState() {
        remoteSessionHadConnected = false
        remoteSessionConnectedAt = nil
        remoteReconnectAttempts = 0
        remoteReconnectPending = false
    }

    #if canImport(UIKit)
        private func handleEnterForeground() {
            isInBackground = false
            // VPN4TV: a tunnel that came up while the app was in the background.
            runSelfChecks()
            // Recover the remote session on resume: a drop deferred while
            // backgrounded, or a connection iOS suspended (whose isConnected
            // flag may still read true against a now-dead socket). A suspension
            // is not a real failure, so the retry budget is restored.
            guard remoteServer != nil, remoteReconnectPending || !commandClient.isConnected else {
                return
            }
            remoteReconnectPending = false
            remoteReconnectAttempts = 0
            if commandClient.isConnected {
                commandClient.disconnect()
            }
            commandClient.connect()
        }
    #endif

    /// A remote session that cannot connect falls back to the local device
    /// immediately: leaving the app in remote mode would just make every
    /// command call fail at the point of use. A drop of an established session
    /// (app suspension, network change, server restart) is recoverable instead,
    /// so it reconnects silently and only surfaces the error once reconnecting
    /// fails too.
    private func handleRemoteControlError(_ error: CommandClient.ConnectionError) {
        guard let server = remoteServer, commandClient.lastError == error else {
            return
        }
        #if canImport(UIKit)
            if isInBackground {
                // A connection cannot be (re)established while iOS has the app
                // suspended, and an alert shown now would be invisible. Defer
                // recovery to the next foreground transition for any error,
                // without spending a retry attempt on a doomed connection.
                remoteSessionConnectedAt = nil
                remoteReconnectAttempts = 0
                remoteReconnectPending = true
                commandClient.lastError = nil
                return
            }
        #endif
        if error.kind == .connectionLost {
            if let connectedAt = remoteSessionConnectedAt,
               Date().timeIntervalSince(connectedAt) >= Self.remoteStableConnectionInterval
            {
                remoteReconnectAttempts = 0
            }
            remoteSessionConnectedAt = nil
            if remoteReconnectAttempts < Self.maxRemoteReconnectAttempts {
                remoteReconnectAttempts += 1
                commandClient.lastError = nil
                commandClient.connect()
                return
            }
        }
        // A non-retryable connect failure, or a dropped session whose retry
        // budget is spent: fall back to the local device, then surface the
        // failure once.
        // VPN4TV: what happened as the title, in the user's language; the
        // connection's own error as the message.
        let title = remoteSessionHadConnected
            ? String(localized: "Disconnected from remote server \(server.displayName)")
            : String(localized: "Couldn't connect to remote server \(server.displayName)")
        exitRemoteControl()
        remoteControlAlert = AlertState(errorTitle: title, message: error.message)
    }
}
