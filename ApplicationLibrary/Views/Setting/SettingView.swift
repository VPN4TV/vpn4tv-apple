import Library
import SwiftUI

#if os(macOS)
    private struct SettingsNavigationPathKey: EnvironmentKey {
        static let defaultValue: Binding<NavigationPath>? = nil
    }

    public extension EnvironmentValues {
        var settingsNavigationPath: Binding<NavigationPath>? {
            get { self[SettingsNavigationPathKey.self] }
            set { self[SettingsNavigationPathKey.self] = newValue }
        }
    }
#endif

public extension Notification.Name {
    static let navigateToSettingsPage = Notification.Name("navigateToSettingsPage")
}

public enum SettingsPage: Hashable {
    case app
    case core, packetTunnel, onDemandRules, profileOverride, remoteControl, sponsors
}

public struct SettingView: View {
    private enum Tabs: Int, CaseIterable, Identifiable {
        var id: Self {
            self
        }

        case app, core, packetTunnel, onDemandRules, profileOverride, remoteControl, sponsors

        #if os(macOS)
            var page: SettingsPage {
                switch self {
                case .app:
                    return .app
                case .core:
                    return .core
                case .packetTunnel:
                    return .packetTunnel
                case .onDemandRules:
                    return .onDemandRules
                case .profileOverride:
                    return .profileOverride
                case .remoteControl:
                    return .remoteControl
                case .sponsors:
                    return .sponsors
                }
            }
        #endif

        var label: some View {
            Label(title, systemImage: iconImage)
        }

        var title: String {
            switch self {
            case .app:
                return String(localized: "App")
            case .core:
                return String(localized: "Core")
            case .packetTunnel:
                return String(localized: "Packet Tunnel")
            case .onDemandRules:
                return String(localized: "On Demand Rules")
            case .profileOverride:
                return String(localized: "Profile Override")
            case .remoteControl:
                return String(localized: "Remote Control")
            case .sponsors:
                return String(localized: "Sponsors")
            }
        }

        private var iconImage: String {
            switch self {
            case .app:
                return "app.badge.fill"
            case .core:
                return "shippingbox.fill"
            case .packetTunnel:
                return "aspectratio.fill"
            case .onDemandRules:
                return "filemenu.and.selection"
            case .profileOverride:
                return "square.dashed.inset.filled"
            case .remoteControl:
                return "antenna.radiowaves.left.and.right"
            case .sponsors:
                return "heart.fill"
            }
        }

        @MainActor
        var contentView: some View {
            Group {
                switch self {
                case .app:
                    AppView()
                case .core:
                    CoreView()
                case .packetTunnel:
                    PacketTunnelView()
                case .onDemandRules:
                    OnDemandRulesView()
                case .profileOverride:
                    ProfileOverrideView()
                case .remoteControl:
                    RemoteControlView()
                case .sponsors:
                    SponsorsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            #if os(iOS)
                .background(Color(uiColor: .systemGroupedBackground))
            #endif
        }

        @MainActor
        var navigationLink: some View {
            #if os(macOS)
                FormNavigationLink(value: page) {
                    label
                }
            #else
                FormNavigationLink {
                    contentView
                } label: {
                    label
                }
            #endif
        }
    }

    #if os(macOS)
        @MainActor
        private static func destinationView(for page: SettingsPage) -> some View {
            Group {
                switch page {
                case .app:
                    AppView()
                case .core:
                    CoreView()
                case .packetTunnel:
                    PacketTunnelView()
                case .onDemandRules:
                    OnDemandRulesView()
                case .profileOverride:
                    ProfileOverrideView()
                case .remoteControl:
                    RemoteControlView()
                case .sponsors:
                    SponsorsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
    #endif

    #if os(iOS)
        @State private var showRemoteControl = false
    #endif

    @EnvironmentObject private var environments: ExtensionEnvironments
    @State private var hwid = ""
    @State private var fakeDnsOn = true
    @State private var autoConnectOn = false

    // VPN4TV: connection toggles ported from Android Settings — FakeDNS (DNS-block
    // bypass, default on) and a single "connect automatically" that drives the
    // always-on on-demand rule (vs the buried OnDemandRules screen).
    @ViewBuilder private var vpn4tvConnectionSection: some View {
        Section("Connection") {
            Toggle(isOn: $fakeDnsOn) {
                Label("Bypass DNS blocking (FakeDNS)", systemImage: "network.badge.shield.half.filled")
            }
            .onChangeCompat(of: fakeDnsOn) { value in
                Task { await SharedPreferences.fakeDnsEnabled.set(value) }
            }
            Toggle(isOn: $autoConnectOn) {
                Label("Connect automatically", systemImage: "bolt.horizontal.circle")
            }
            .onChangeCompat(of: autoConnectOn) { value in
                Task {
                    await SharedPreferences.onDemandEnabled.set(value)
                    try? await environments.extensionProfile?.updateOnDemand(enabled: value, useDefaultRules: true)
                }
            }
            // Bring-your-own-key import lives in Settings, matching Android.
            #if os(tvOS)
                FormNavigationLink {
                    LanImportView().environmentObject(environments)
                } label: {
                    Label("Import over local network", systemImage: "network")
                }
            #else
                FormNavigationLink {
                    PasteImportView().environmentObject(environments)
                } label: {
                    Label("Import from link or key", systemImage: "link")
                }
            #endif
        }
    }

    // VPN4TV: brand + support About section, shown on ALL platforms (upstream's
    // was tvOS-hidden and linked only to sing-box). Version + core + copyable
    // device id (the support workflow needs the user to read it back) + Telegram
    // channel/support + OSS licenses.
    @ViewBuilder private var vpn4tvAboutSection: some View {
        Section("About") {
            HStack {
                Label("Version", systemImage: "info.circle")
                Spacer()
                Text(verbatim: "VPN4TV \(Bundle.main.version)")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Label("Core", systemImage: "shippingbox")
                Spacer()
                Text(verbatim: VTVersion())
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
            Button {
                #if os(macOS)
                    let pb = NSPasteboard.general; pb.clearContents(); pb.setString(hwid, forType: .string)
                #elseif os(iOS)
                    UIPasteboard.general.string = hwid
                #endif
            } label: {
                HStack {
                    Label("Device ID", systemImage: "number")
                    Spacer()
                    Text(verbatim: hwid)
                        .font(.footnote.monospaced()).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            .buttonStyle(.plain)

            Link(destination: URL(string: "tg://resolve?domain=VPN4TV")!) {
                Label("Telegram channel @VPN4TV", systemImage: "paperplane.fill")
            }
            Link(destination: URL(string: "tg://resolve?domain=vpn4tv_support")!) {
                Label("Support @vpn4tv_support", systemImage: "questionmark.circle.fill")
            }

            #if !os(tvOS)
                RequestReviewButton {
                    Label("Rate on the App Store", systemImage: "star.fill")
                }
            #endif
            FormNavigationLink {
                VPN4TVLicensesView()
            } label: {
                Label("Open-source licenses", systemImage: "doc.text.fill")
            }
        }
    }

    public init() {}
    public var body: some View {
        FormView {
            Section {
                Tabs.app.navigationLink
                Tabs.core.navigationLink
                #if !os(tvOS)
                    Tabs.packetTunnel.navigationLink
                #endif
                Tabs.onDemandRules.navigationLink
                Tabs.profileOverride.navigationLink
                #if !os(tvOS)
                    remoteControlLink
                #endif
                #if JAILBREAK
                    FormNavigationLink {
                        JailbreakView()
                    } label: {
                        Label("Jailbreak", systemImage: "lock.shield.fill")
                    }
                #endif
            }
            vpn4tvConnectionSection
            vpn4tvAboutSection
        }
        .task {
            hwid = await HwidService.get()
            fakeDnsOn = await SharedPreferences.fakeDnsEnabled.get()
            autoConnectOn = await SharedPreferences.onDemandEnabled.get()
        }
        #if os(macOS)
        .formNavigationDestination(for: SettingsPage.self) { page in
            Self.destinationView(for: page)
        }
        #endif
    }

    #if !os(tvOS)
        private var remoteControlLink: some View {
            #if os(iOS)
                NavigationLink(isActive: $showRemoteControl) {
                    Tabs.remoteControl.contentView
                } label: {
                    Tabs.remoteControl.label
                }
                .onReceive(NotificationCenter.default.publisher(for: .navigateToSettingsPage)) { notification in
                    guard let page = notification.object as? SettingsPage, page == .remoteControl else { return }
                    Task {
                        // Wait for the tab switch to install this view before pushing.
                        try? await Task.sleep(nanoseconds: NSEC_PER_MSEC * 300)
                        showRemoteControl = true
                    }
                }
            #else
                Tabs.remoteControl.navigationLink
            #endif
        }
    #endif
}
