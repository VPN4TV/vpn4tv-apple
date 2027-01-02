#if os(iOS)
    import Library
    import NetworkExtension
    import SwiftUI

    /// VPN4TV: the app as Assistive Access shows it (iOS 26 and later: SFI's
    /// Application, UISupportsAssistiveAccess in Info.plist): the state, one
    /// large Connect or Disconnect and the key's name, nothing else (HIG,
    /// accessibility › Assistive Access: the core function only, one
    /// interaction per screen). The data notice comes first on a fresh
    /// install, as in every other mode. Without the VPN configuration Connect
    /// opens the permission screen as the next screen (its Continue is the
    /// system's question) and then connects, as Home's Connect does. Without
    /// a key there is nothing to connect with: «Ключ не добавлен» and the
    /// button stays off; a key is added in the usual mode, as are the
    /// servers, the settings and the log.
    public struct VPN4TVAssistiveAccessView: View {
        @EnvironmentObject private var environments: ExtensionEnvironments
        @State private var noticeAccepted = VPN4TVDataNoticeView.shown

        public init() {}

        public var body: some View {
            if noticeAccepted {
                AssistiveConnectView(profile: environments.extensionProfile ?? .unconfigured)
            } else {
                VPN4TVDataNoticeView.firstUse {
                    noticeAccepted = true
                }
            }
        }
    }

    /// The one screen: what the VPN is doing, the button, the key.
    private struct AssistiveConnectView: View {
        @EnvironmentObject private var environments: ExtensionEnvironments
        @Environment(\.scenePhase) private var scenePhase
        @ObservedObject var profile: ExtensionProfile

        /// The selected key's name; nil without a key.
        @State private var keyName: String?
        @State private var keysLoaded = false
        /// Connect was pressed and the system has not reported the start yet.
        @State private var isStarting = false
        @State private var pressedAt = Date.distantPast
        /// A start from this button, until the system says how it went.
        @State private var startPending = false
        @State private var askingPermission = false
        @State private var alert: AlertState?
        @State private var haptic = VPN4TVHapticTrigger()

        var body: some View {
            NavigationStackCompat {
                content
                    .pushDestination(isPresented: $askingPermission) {
                        VPN4TVAllowVPNView {
                            await vpnAllowed()
                        }
                    }
            }
            .alert($alert)
            .vpn4tvHaptics(haptic)
            .onAppear {
                environments.postReload()
                Task {
                    // As Home: saved configurations to this build's shape
                    // before a start reads them.
                    if await SavedConfigUpgrade.runIfNeeded() {
                        try? await environments.applySelectedProfile()
                    }
                    await loadKey()
                }
            }
            .onChangeCompat(of: scenePhase) { phase in
                if phase == .active {
                    environments.postReload()
                    Task { await loadKey() }
                }
            }
            .onReceive(environments.profileUpdate) { _ in Task { await loadKey() } }
            .onReceive(environments.selectedProfileUpdate) { _ in Task { await loadKey() } }
            .onChangeCompat(of: profile.status) { status in
                if status != .disconnected {
                    isStarting = false
                }
                if status == .connected, startPending {
                    startPending = false
                    haptic.play(.success)
                } else if status == .disconnected, startPending {
                    startPending = false
                    haptic.play(.error)
                }
            }
            // VoiceOver hears the new state, as on Home.
            .onChangeCompat(of: statusText) { text in
                if scenePhase == .active {
                    VPN4TVAccessibility.announce(text)
                }
            }
        }

        private var content: some View {
            GeometryReader { proxy in
                ScrollView {
                    VStack(spacing: 28) {
                        Spacer(minLength: 0)
                        HStack(spacing: 14) {
                            if isConnecting {
                                ProgressView()
                                    .accessibilityHidden(true)
                            }
                            Text(statusText)
                                .font(.largeTitle.bold())
                                .foregroundStyle(statusColor)
                                .multilineTextAlignment(.center)
                        }
                        Button {
                            press()
                        } label: {
                            buttonLabel
                                .font(.title.bold())
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity, minHeight: 88)
                                // Disconnect: the text colour on the light
                                // gray, as on Home; Connect keeps white on
                                // the purple.
                                .foregroundStyle(showsDisconnect || isConnecting ? AnyShapeStyle(Color.primary) : AnyShapeStyle(HierarchicalShapeStyle.primary))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(showsDisconnect || isConnecting ? Color.vpn4tvDisconnectFill : Color.vpn4tvBrand)
                        .controlSize(.large)
                        .disabled(!buttonEnabled)
                        if keysLoaded {
                            if let keyName {
                                Text(verbatim: keyName)
                                    .font(.title3)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            } else {
                                Text("No Key Added")
                                    .font(.title3)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: 520)
                    .padding(24)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
            }
        }

        // MARK: - state, as Home reads it

        private var isConnecting: Bool {
            isStarting || profile.isPreparing || profile.status == .connecting
        }

        private var showsDisconnect: Bool {
            !isConnecting && profile.status.isConnectedStrict
        }

        private var buttonEnabled: Bool {
            guard keyName != nil, !environments.extensionProfileLoading else { return false }
            if isConnecting { return true }
            switch profile.status {
            case .disconnected, .connected, .reasserting: return true
            default: return false
            }
        }

        @ViewBuilder private var buttonLabel: some View {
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

        private var statusColor: Color {
            if isConnecting { return .vpn4tvCaution }
            switch profile.status {
            case .connected, .reasserting: return .vpn4tvSuccess
            case .disconnecting: return .vpn4tvCaution
            default: return .secondary
            }
        }

        // MARK: - actions

        /// Connect or Disconnect; before the VPN is allowed, its permission
        /// screen first.
        private func press() {
            // The second tap of a double one is neither Cancel nor Disconnect.
            guard Date().timeIntervalSince(pressedAt) > 0.8 else { return }
            if isConnecting {
                isStarting = false
                startPending = false
                Task { try? await profile.cancelStart() }
                return
            }
            pressedAt = Date()
            guard keyName != nil, !isStarting else { return }
            guard let target = environments.extensionProfile else {
                askingPermission = true
                return
            }
            if target.status.isConnectedStrict {
                Task {
                    do {
                        try await target.stop()
                    } catch {
                        haptic.play(.error)
                        alert = AlertState(action: "stop service", error: error)
                    }
                }
            } else if target.status == .disconnected {
                isStarting = true
                Task { await start(target) }
            }
        }

        private func start(_ target: ExtensionProfile) async {
            startPending = true
            do {
                try await target.start()
                // From here the system's status drives the button; should it
                // not move at all, the button must not stay blocked.
                try? await Task.sleep(nanoseconds: 3 * NSEC_PER_SEC)
                if target.status == .disconnected {
                    isStarting = false
                    if startPending {
                        haptic.play(.error)
                    }
                    startPending = false
                }
            } catch is CancellationError {
                // Cancelled; the button may be at the next start already.
            } catch {
                isStarting = false
                if startPending {
                    haptic.play(.error)
                }
                startPending = false
                alert = AlertState(action: "start service", error: error)
            }
        }

        /// The permission screen added the VPN configuration: back to the
        /// button, and the Connect that asked for it goes on.
        private func vpnAllowed() async {
            await environments.reload()
            askingPermission = false
            guard let configured = environments.extensionProfile, configured.status == .disconnected, !isStarting else {
                return
            }
            isStarting = true
            await start(configured)
        }

        private func loadKey() async {
            let list = (try? await ProfileManager.list()) ?? []
            let selected = await SharedPreferences.selectedProfileID.get()
            keyName = (list.first { $0.id == selected } ?? list.first)?.name
            keysLoaded = true
        }
    }
#endif
