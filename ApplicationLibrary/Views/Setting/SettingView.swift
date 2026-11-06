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
                return String(localized: "Auto-Connect")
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
    @State private var bypassLanOn = true
    @State private var allThroughVpnOn = false
    @State private var reloading = false
    @State private var reloadAgain = false
    @State private var alert: AlertState?

    // VPN4TV: connection toggles ported from Android Settings — FakeDNS (DNS-block
    // bypass, default on) and a single "connect automatically" that drives the
    // always-on on-demand rule (vs the buried OnDemandRules screen).
    @ViewBuilder private var vpn4tvConnectionSection: some View {
        Section("Connection") {
            Toggle(isOn: $fakeDnsOn) {
                Label("Bypass DNS blocking (FakeDNS)", systemImage: "network.badge.shield.half.filled")
            }
            .onChangeCompat(of: fakeDnsOn) { value in
                Task {
                    // VPN4TV: .task loading the saved value lands here too: only a
                    // real change rewrites the saved start options, which a start
                    // by the system (Control Center, on-demand) runs with.
                    guard await SharedPreferences.fakeDnsEnabled.get() != value else { return }
                    await SharedPreferences.fakeDnsEnabled.set(value)
                    // The user's choice, not the self-heal's from an earlier session.
                    await SharedPreferences.fakeDnsAutoDisabled.set(false)
                    await environments.extensionProfile?.refreshStartOptionsSnapshot()
                }
            }
            Toggle(isOn: $bypassLanOn) {
                Label("Bypass LAN", systemImage: "house")
            }
            .onChangeCompat(of: bypassLanOn) { value in
                Task {
                    // VPN4TV: as FakeDNS above.
                    guard await SharedPreferences.bypassLan.get() != value else { return }
                    await SharedPreferences.bypassLan.set(value)
                    await environments.extensionProfile?.refreshStartOptionsSnapshot()
                }
            }
            // Auto-connect lives in the Automatic Start screen (on-demand modes);
            // a duplicate toggle here was redundant.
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

    // VPN4TV: "Everything through VPN" — off: Russian sites and services go
    // direct (Russia direct, put in by the extension at every start and
    // reload). Unlike the toggles above it applies at once: a change reloads a
    // connected tunnel. Its own section, the explanation and the torrents note
    // right under the toggle: on Apple TV the focus scrolls the form, and a
    // note further down might never come into view. On the Mac they go in the
    // label, as FormToggle does there.
    @ViewBuilder private var vpn4tvRoutingSection: some View {
        #if os(macOS)
            Section {
                allThroughVpnToggle {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Everything through VPN", systemImage: "globe")
                        Text("Off: Russian sites and services (.ru, .рф, Yandex, VK, banks, Gosuslugi) open directly, bypassing the VPN. On: everything goes through the VPN.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("Torrents always go direct, outside the VPN, under the terms of use.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        #else
            Section {
                allThroughVpnToggle {
                    Label("Everything through VPN", systemImage: "globe")
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Off: Russian sites and services (.ru, .рф, Yandex, VK, banks, Gosuslugi) open directly, bypassing the VPN. On: everything goes through the VPN.")
                    Text("Torrents always go direct, outside the VPN, under the terms of use.")
                        .font(.caption2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        #endif
    }

    private func allThroughVpnToggle(@ViewBuilder label: () -> some View) -> some View {
        Toggle(isOn: $allThroughVpnOn, label: label)
            .onChangeCompat(of: allThroughVpnOn) { value in
                Task {
                    // .task loading the saved value lands here too: only a real change reloads.
                    guard await SharedPreferences.allThroughVpn.get() != value else { return }
                    await SharedPreferences.allThroughVpn.set(value)
                    await reloadIfConnected()
                }
            }
    }

    /// Reload a connected tunnel so a change applies now. Changes made while a
    /// reload is under way are merged into one more reload after it, so two
    /// reloads never run in the extension at once. VPN4TV: a stopped tunnel
    /// gets fresh saved start options instead, for a start by the system.
    private func reloadIfConnected() async {
        if reloading {
            reloadAgain = true
            return
        }
        reloading = true
        defer { reloading = false }
        repeat {
            reloadAgain = false
            guard let profile = environments.extensionProfile else { return }
            guard profile.status.isConnectedStrict else {
                await profile.refreshStartOptionsSnapshot()
                return
            }
            do {
                try await profile.reloadService()
            } catch {
                alert = AlertState(action: "reload service", error: error)
                return
            }
        } while reloadAgain
    }

    // VPN4TV: brand + support About section, shown on ALL platforms (upstream's
    // was tvOS-hidden and linked only to sing-box). Version + core + copyable
    // installation id (the support workflow needs the user to read it back) + Telegram
    // channel/support + OSS licenses.
    @ViewBuilder private var vpn4tvAboutSection: some View {
        Section("About") {
            HStack {
                Label("Version", systemImage: "info.circle")
                Spacer()
                Text(verbatim: "VPN4TV \(Bundle.main.version)")
                    .foregroundStyle(.secondary)
            }
            // Tapping the core row opens the Core service screen (data size,
            // working directory, beta flags) — no separate top-level menu entry.
            FormNavigationLink {
                CoreView()
            } label: {
                HStack {
                    Label("Core", systemImage: "shippingbox")
                    Spacer()
                    Text(verbatim: VTVersion())
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                }
            }
            Button {
                #if os(macOS)
                    let pb = NSPasteboard.general; pb.clearContents(); pb.setString(hwid, forType: .string)
                #elseif os(iOS)
                    UIPasteboard.general.string = hwid
                #endif
            } label: {
                HStack {
                    Label("Installation ID", systemImage: "number")
                    Spacer()
                    Text(verbatim: hwid)
                        .font(.footnote.monospaced()).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            .buttonStyle(.plain)

            // VPN4TV: the Telegram app, else t.me in the browser (a tg:// link
            // with no app to take it did nothing); tvOS opens neither, so the
            // handles are text there.
            #if os(tvOS)
                Label("Telegram channel @VPN4TV", systemImage: "paperplane.fill")
                Label("Support @vpn4tv_support", systemImage: "questionmark.circle.fill")
            #else
                Button {
                    openTelegram("VPN4TV")
                } label: {
                    Label("Telegram channel @VPN4TV", systemImage: "paperplane.fill")
                }
                Button {
                    openTelegram("vpn4tv_support")
                } label: {
                    Label("Support @vpn4tv_support", systemImage: "questionmark.circle.fill")
                }
            #endif

            // VPN4TV: Send to support, the crash and OOM reports and the
            // network tests, which had a tab of their own (Tools).
            FormNavigationLink {
                DiagnosticsView()
            } label: {
                Label("Diagnostics", systemImage: "stethoscope")
            }

            #if !os(tvOS)
                RequestReviewButton {
                    Label("Rate on the App Store", systemImage: "star.fill")
                }
            #endif
            // VPN4TV: what the app sends and the privacy policy (App Review 5.1.1).
            FormNavigationLink {
                VPN4TVDataNoticeView()
            } label: {
                Label("Data and privacy", systemImage: "hand.raised.fill")
            }
            FormNavigationLink {
                VPN4TVLicensesView()
            } label: {
                Label("Open-source licenses", systemImage: "doc.text.fill")
            }
        }
    }

    #if !os(tvOS)
        @Environment(\.openURL) private var openURL

        private func openTelegram(_ domain: String) {
            openURL(URL(string: "tg://resolve?domain=\(domain)")!) { accepted in
                if !accepted {
                    openURL(URL(string: "https://t.me/\(domain)")!)
                }
            }
        }
    #endif

    public init() {}
    public var body: some View {
        FormView {
            Section {
                Tabs.app.navigationLink
                // VPN4TV: Core moved under About; Packet Tunnel + Profile
                // Override moved to Advanced Settings at the bottom; remote
                // control was removed from this fork.
                Tabs.onDemandRules.navigationLink
                #if JAILBREAK
                    FormNavigationLink {
                        JailbreakView()
                    } label: {
                        Label("Jailbreak", systemImage: "lock.shield.fill")
                    }
                #endif
            }
            vpn4tvConnectionSection
            vpn4tvRoutingSection
            vpn4tvAboutSection
            Section("Advanced Settings") {
                #if !os(tvOS)
                    Tabs.packetTunnel.navigationLink
                #endif
                Tabs.profileOverride.navigationLink
            }
        }
        .task {
            hwid = await HwidService.get()
            fakeDnsOn = await SharedPreferences.fakeDnsEnabled.get()
            bypassLanOn = await SharedPreferences.bypassLan.get()
            allThroughVpnOn = await SharedPreferences.allThroughVpn.get()
        }
        .alert($alert)
        #if os(macOS)
        .formNavigationDestination(for: SettingsPage.self) { page in
            Self.destinationView(for: page)
        }
        #endif
    }

}
