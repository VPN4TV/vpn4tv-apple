#if os(iOS)
    import AppIntents
#endif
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
                // VPN4TV: what is left of upstream's Profile Override are two
                // route switches: named for them, under 15 characters.
                return String(localized: "Routes")
            case .remoteControl:
                return String(localized: "Remote Control")
            case .sponsors:
                return String(localized: "Sponsors")
            }
        }

        // VPN4TV: outline symbols throughout, as SF Symbols suggest next to
        // text in a list, each by the row's meaning (HIG, sf-symbols and
        // icons: one style): upstream's were filled and outline mixed, some
        // named by the system for something else (app.badge.fill reads
        // «Уведомления», filemenu.and.selection, aspectratio.fill). All exist
        // since iOS 14 except autostartstop (iOS 16.1).
        private var iconImage: String {
            switch self {
            case .app:
                return "slider.horizontal.3"
            case .core:
                return "cpu"
            case .packetTunnel:
                return "lock.shield"
            case .onDemandRules:
                // The automatic start and stop sign; a circular arrow before it.
                if #available(iOS 16.1, *) {
                    return "autostartstop"
                }
                return "arrow.triangle.2.circlepath"
            case .profileOverride:
                return "point.topleft.down.curvedto.point.bottomright.up"
            case .remoteControl:
                return "antenna.radiowaves.left.and.right"
            case .sponsors:
                return "heart"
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
    #if !os(tvOS)
        @State private var installationIDCopied = false
        @State private var copiedReset: Task<Void, Never>?
    #endif
    @State private var fakeDnsOn = true
    @State private var bypassLanOn = true
    @State private var allThroughVpnOn = false
    @State private var reloading = false
    @State private var reloadAgain = false
    @State private var alert: AlertState?

    // VPN4TV: connection toggles ported from Android Settings — FakeDNS (DNS-block
    // bypass, default on) and a single "connect automatically" that drives the
    // always-on on-demand rule (vs the buried OnDemandRules screen). Each says
    // what it does in Android's words (HIG, writing: if the label isn't
    // enough, add an explanation): in its section's footer on the iPhone and
    // the TV, right under the switch, so the TV's focus brings it into view;
    // in the label on the Mac, as FormToggle does there.
    @ViewBuilder private var vpn4tvConnectionSection: some View {
        #if os(macOS)
            Section("Connection") {
                fakeDnsToggle {
                    explainedLabel("Bypass DNS Blocking (FakeDNS)", systemImage: "network.badge.shield.half.filled", Self.fakeDnsExplanation)
                }
                bypassLanToggle {
                    explainedLabel("Bypass LAN", systemImage: "point.3.connected.trianglepath.dotted", Self.bypassLanExplanation)
                }
                importLink
            }
        #else
            Section {
                fakeDnsToggle {
                    Label("Bypass DNS Blocking (FakeDNS)", systemImage: "network.badge.shield.half.filled")
                }
            } header: {
                Text("Connection")
            } footer: {
                Text(Self.fakeDnsExplanation)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                bypassLanToggle {
                    Label("Bypass LAN", systemImage: "point.3.connected.trianglepath.dotted")
                }
            } footer: {
                Text(Self.bypassLanExplanation)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                importLink
            }
        #endif
    }

    private static var fakeDnsExplanation: LocalizedStringKey {
        "Site addresses are looked up on the VPN server, so your ISP can't spoof them. Turn off if connecting hangs."
    }

    private static var bypassLanExplanation: LocalizedStringKey {
        "Local network bypasses the VPN: Chromecast, media servers, router and printers keep working."
    }

    #if os(macOS)
        private func explainedLabel(_ title: LocalizedStringKey, systemImage: String, _ explanation: LocalizedStringKey) -> some View {
            VStack(alignment: .leading, spacing: 4) {
                Label(title, systemImage: systemImage)
                Text(explanation)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    #endif

    private func fakeDnsToggle(@ViewBuilder label: () -> some View) -> some View {
        Toggle(isOn: $fakeDnsOn, label: label)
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
    }

    private func bypassLanToggle(@ViewBuilder label: () -> some View) -> some View {
        Toggle(isOn: $bypassLanOn, label: label)
            .onChangeCompat(of: bypassLanOn) { value in
                Task {
                    // VPN4TV: as FakeDNS above.
                    guard await SharedPreferences.bypassLan.get() != value else { return }
                    await SharedPreferences.bypassLan.set(value)
                    await environments.extensionProfile?.refreshStartOptionsSnapshot()
                }
            }
    }

    // Auto-connect lives in the Automatic Start screen (on-demand modes);
    // a duplicate toggle here was redundant.
    // Bring-your-own-key import lives in Settings, matching Android.
    @ViewBuilder private var importLink: some View {
        #if os(tvOS)
            FormNavigationLink {
                LanImportView().environmentObject(environments)
            } label: {
                Label("Import over Local Network", systemImage: "network")
            }
        #else
            FormNavigationLink {
                PasteImportView().environmentObject(environments)
            } label: {
                Label("Import from Link or Key", systemImage: "link")
            }
        #endif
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
                        Label("Everything Through VPN", systemImage: "globe")
                        Text("Off: Russian sites and services (.ru, .рф, Yandex, VK, banks, Gosuslugi) open directly, bypassing the VPN. On: everything goes through the VPN.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("Torrents always go direct, outside the VPN, under the terms of use.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                // VPN4TV: chosen programs past the VPN, or only they through it.
                FormNavigationLink {
                    PerAppView().environmentObject(environments)
                } label: {
                    Label("Per-app Proxy", systemImage: "square.grid.2x2")
                }
            }
        #else
            Section {
                allThroughVpnToggle {
                    Label("Everything Through VPN", systemImage: "globe")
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
            // VPN4TV: one stop for VoiceOver, «Версия, VPN4TV …»: the symbol
            // was a stop of its own, read «Информация» (HIG, VoiceOver:
            // decorative images left out).
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Version"))
            .accessibilityValue(Text(verbatim: "VPN4TV \(Bundle.main.version)"))
            // Tapping the core row opens the Core service screen (data size,
            // working directory) — no separate top-level menu entry.
            FormNavigationLink {
                CoreView()
            } label: {
                HStack {
                    Label("Core", systemImage: "cpu")
                    Spacer()
                    Text(verbatim: VTDisplayVersion())
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                }
            }
            #if os(tvOS)
                // Nothing to copy to on the TV; its wide row holds the whole ID.
                Button {} label: {
                    HStack {
                        Label("Installation ID", systemImage: "number")
                        Spacer()
                        Text(verbatim: hwid)
                            .font(.footnote.monospaced()).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
                .buttonStyle(.plain)
            #else
                installationIDRow
            #endif

            // VPN4TV: the Telegram app, else t.me in the browser (a tg:// link
            // with no app to take it did nothing); tvOS opens neither, so the
            // handles are text there.
            // The channel tells of the subscription sold through Telegram, so it
            // is not named where the key is bought in the app (App Review 3.1.1).
            #if os(tvOS)
                if !StoreBilling.shared.buysInStore {
                    Label("Telegram Channel @VPN4TV", systemImage: "paperplane")
                }
                Label("Support @vpn4tv_support", systemImage: "questionmark.circle")
            #else
                if !StoreBilling.shared.buysInStore {
                    Button {
                        openTelegram("VPN4TV")
                    } label: {
                        Label("Telegram Channel @VPN4TV", systemImage: "paperplane")
                    }
                }
                Button {
                    openTelegram("vpn4tv_support")
                } label: {
                    Label("Support @vpn4tv_support", systemImage: "questionmark.circle")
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
                // VPN4TV: only once the app is in the App Store: until then
                // the row could do nothing (App Review 2.1, HIG, feedback).
                if let appStoreID = AppConfiguration.appStoreID {
                    RequestReviewButton(appStoreID: appStoreID) {
                        Label("Rate on the App Store", systemImage: "star")
                    }
                }
            #endif
            // VPN4TV: what the app sends and the privacy policy (App Review 5.1.1).
            FormNavigationLink {
                VPN4TVDataNoticeView()
            } label: {
                Label("Data & Privacy", systemImage: "hand.raised")
            }
            FormNavigationLink {
                VPN4TVLicensesView()
            } label: {
                Label("Open-Source Licenses", systemImage: "doc.text")
            }
            // VPN4TV: the program is free software: where its source is.
            #if os(tvOS)
                HStack {
                    Label("Source Code", systemImage: "chevron.left.forwardslash.chevron.right")
                    Spacer()
                    Text(verbatim: "github.com/VPN4TV/vpn4tv-apple").font(.footnote).foregroundStyle(.secondary)
                }
            #else
                Link(destination: URL(string: VPN4TVLicensesView.source)!) {
                    Label("Source Code", systemImage: "chevron.left.forwardslash.chevron.right")
                }
            #endif
        }
    }

    #if !os(tvOS)
        // VPN4TV: the installation ID whole, under its name and wrapping (the
        // person reads it out to support), not cut in the middle; a tap copies
        // it, which the row says with its copy symbol and «Скопировано» for a
        // moment, VoiceOver included (HIG, typography: no truncation in a
        // scrolling list; feedback: confirm what was done).
        private var installationIDRow: some View {
            Button {
                copyInstallationID()
            } label: {
                HStack(spacing: 8) {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Installation ID")
                            Text(verbatim: hwid)
                                .font(.footnote.monospaced())
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } icon: {
                        Image(systemName: "number")
                    }
                    Spacer(minLength: 8)
                    if installationIDCopied {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark")
                            Text("Copied")
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    } else {
                        Image(systemName: "doc.on.doc")
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // One button for VoiceOver: «ID установки, <ID>, кнопка», the
            // symbols left out.
            .accessibilityLabel(Text("Installation ID"))
            .accessibilityValue(Text(verbatim: hwid))
            .accessibilityHint(Text("Copies the installation ID"))
        }

        private func copyInstallationID() {
            guard !hwid.isEmpty else { return }
            #if os(macOS)
                let pb = NSPasteboard.general; pb.clearContents(); pb.setString(hwid, forType: .string)
            #else
                UIPasteboard.general.string = hwid
            #endif
            withAnimation { installationIDCopied = true }
            VPN4TVAccessibility.announce(String(localized: "Copied"))
            copiedReset?.cancel()
            copiedReset = Task {
                try? await Task.sleep(nanoseconds: 2 * NSEC_PER_SEC)
                guard !Task.isCancelled else { return }
                withAnimation { installationIDCopied = false }
            }
        }
    #endif

    #if os(iOS)
        /// VPN4TV: VPN4TV's page in the Shortcuts app (HIG, App Shortcuts:
        /// make them discoverable in the app), where all its actions are and
        /// an automation is set up, such as «opened YouTube — turn VPN4TV on».
        /// The system's own button (ShortcutsLink), iOS 16 and later; next to
        /// Auto-Connect, the other way to connect without opening the app.
        @ViewBuilder private var shortcutsSection: some View {
            if #available(iOS 16.0, *) {
                Section {
                    ShortcutsLink()
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                        .accessibilityIdentifier("vpn4tv.shortcuts")
                } header: {
                    Text("Siri and Shortcuts")
                } footer: {
                    Text("Turn VPN4TV on by voice or automatically, for example when you open YouTube.")
                }
            }
        }
    #endif

    #if !os(tvOS)
        @Environment(\.openURL) private var openURL

        private func openTelegram(_ domain: String) {
            openURL.telegram(domain)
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
                        Label("Jailbreak", systemImage: "lock.open")
                    }
                #endif
            }
            #if os(iOS)
                shortcutsSection
            #endif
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
