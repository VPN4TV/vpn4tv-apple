import Library
import SwiftUI

// VPN4TV: what the app sends and to whom, on a screen before first use (App
// Review 5.4 for VPN apps) and in Settings > About with the privacy policy
// (5.1.1). The same facts as vpn4tv.com/privacy.html. On first use it is the
// app's whole window, before the VPN permission and before any tab
// (firstUse, shown by each platform's MainView).
public struct VPN4TVDataNoticeView: View {
    public static let privacyPolicy = URL(string: "https://vpn4tv.com/privacy.html")!

    /// Once per install: in the app's own defaults, which a reinstall clears and
    /// the system never purges (settings.db sits in Library/Caches on tvOS).
    private static let shownKey = "vpn4tv.data_notice_shown"

    public static var shown: Bool {
        get { UserDefaults.standard.bool(forKey: shownKey) }
        set { UserDefaults.standard.set(newValue, forKey: shownKey) }
    }

    /// Set on the first-use screen: its Continue button. Nil in Settings.
    private let onContinue: (() -> Void)?

    public init(onContinue: (() -> Void)? = nil) {
        self.onContinue = onContinue
    }

    /// The notice as the first screen of a new install: Continue records it
    /// (`shown`) and hands over to the app (`accepted`), whose first screen is
    /// then Home on the iPhone and the iPad (the VPN permission comes with the
    /// first Connect) and the VPN permission on Apple TV and the Mac.
    public static func firstUse(_ accepted: @escaping () -> Void) -> VPN4TVDataNoticeView {
        VPN4TVDataNoticeView(onContinue: {
            shown = true
            accepted()
        })
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    #if os(tvOS)
        @FocusState private var continueFocused: Bool
        @State private var showPolicyCode = false
    #endif
    #if os(iOS)
        /// VPN4TV: «Отправлять отчёты о сбоях», in Settings
        /// (ReportUploader.automaticUploadsEnabled).
        @State private var sendsCrashReports = ReportUploader.automaticUploadsEnabled
    #endif

    public var body: some View {
        #if os(tvOS)
            // No ScrollView on the TV: it scrolls only by moving the focus, and
            // nothing above Continue takes it, so a longer page could be neither
            // read to the end nor left. Everything fits one screen instead, and
            // Continue has the focus.
            if onContinue == nil {
                // In Settings: under the tab bar and titled as its row, like the
                // other pages there; the policy button takes the focus.
                ScrollView { tvContent }
                    .navigationTitle("Data & Privacy")
            } else {
                tvContent
            }
        #else
            if onContinue == nil {
                // In Settings: a short bar title in one line (HIG, toolbars ›
                // titles: under 15 characters; «Данные и конфиденциальность»
                // is 27), which VoiceOver reads first; the row that opens it
                // keeps the long name.
                ScrollView { content }
                    .navigationTitle("Data")
                #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                #endif
            } else {
                // The first screen: in the middle when it fits (the iPad, the
                // Mac), from the top with a scroll when it does not; on the
                // iPhone the tabs' grouped background, so nothing flashes
                // when Continue brings them.
                GeometryReader { proxy in
                    ScrollView {
                        content
                            .frame(minHeight: proxy.size.height)
                    }
                }
                #if os(iOS)
                .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
                #endif
            }
        #endif
    }

    // The VPN's own data first: what App Review asks of a VPN app (5.4). On the
    // TV four items fit one screen in every language, five do not.
    private static let items: [(String, LocalizedStringKey, LocalizedStringKey)] = [
        ("hand.raised", "Your Traffic",
         "No ads or trackers. We do not record the contents of your traffic and do not pass your data to anyone. To stop spam and attacks, our VPN servers keep a connection log for up to 3 days: the time, your IP address, the subscription number and the addresses you connected to. The amount of traffic is counted too."),
        ("arrow.triangle.2.circlepath", "Key Updates",
         "A key update sends a random number made at install, the system name and the app version. The VPN4TV server does not keep them."),
        ("exclamationmark.triangle", "Crash Reports",
         "After a crash: the device model, the system and app versions and the error text, without account data or traffic. Kept up to 90 days."),
        ("doc.text", "The Log",
         "Stays on this device. It reaches support only when you press Send to Support."),
    ]

    /// VPN4TV: the crash reports' item, where the iPhone and the iPad say how
    /// to stop them (crashReportsChoice).
    private static let crashReportsIndex = 2

    #if os(tvOS)
        // In Settings the page begins under its title, 302 points from the top:
        // closer rows there, or the longest languages end below the screen's
        // edge, and the focus, which alone scrolls, has nothing above the policy
        // to come back up with.
        private var tvContent: some View {
            VStack(alignment: .leading, spacing: onContinue == nil ? 32 : 48) {
                if onContinue != nil {
                    Text("Data VPN4TV Uses")
                        .font(.title2).fontWeight(.bold)
                        .accessibilityAddTraits(.isHeader)
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 64, alignment: .top), GridItem(.flexible(), alignment: .top)],
                          alignment: .leading, spacing: onContinue == nil ? 36 : 44)
                {
                    ForEach(Self.items.indices, id: \.self) { index in
                        let item = Self.items[index]
                        self.item(item.0, item.1, item.2)
                    }
                }
                HStack(alignment: .center, spacing: 28) {
                    policy
                    Spacer()
                    if let onContinue {
                        Button("Continue", action: onContinue)
                            .buttonStyle(.borderedProminent)
                            .focused($continueFocused)
                            .accessibilityIdentifier("vpn4tv.dataNotice.continue")
                    }
                }
            }
            .frame(maxWidth: 1700)
            .frame(maxWidth: .infinity, maxHeight: onContinue == nil ? nil : .infinity)
            .onAppear {
                if onContinue != nil {
                    continueFocused = true
                }
            }
            .fullScreenCover(isPresented: $showPolicyCode) {
                policyCode
            }
        }

        // Only when the policy is chosen: a QR next to the notice could pass for
        // the one that adds a subscription.
        private var policyCode: some View {
            VStack(spacing: 32) {
                Text("Privacy Policy")
                    .font(.title2).fontWeight(.bold)
                    .accessibilityAddTraits(.isHeader)
                ExternalQRCodeView(
                    content: Self.privacyPolicy.absoluteString,
                    foregroundColor: CGColor(gray: 0, alpha: 1),
                    backgroundColor: CGColor(gray: 1, alpha: 1)
                )
                .frame(width: 360, height: 360)
                Text("Scan it with your phone's camera to open the page")
                    .font(.callout).foregroundStyle(.secondary)
                Text(verbatim: "vpn4tv.com/privacy.html")
                    .font(.headline)
                Button("Close") { showPolicyCode = false }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: UIColor { $0.userInterfaceStyle == .light ? .white : .black }).ignoresSafeArea())
        }
    #endif

    private var content: some View {
        VStack(alignment: .leading, spacing: 18) {
            // In Settings the bar has the title.
            if onContinue != nil {
                Text("Data VPN4TV Uses")
                    .font(.title2).fontWeight(.bold)
                    .accessibilityAddTraits(.isHeader)
            }
            ForEach(Self.items.indices, id: \.self) { index in
                let item = Self.items[index]
                self.item(item.0, item.1, item.2, crashReports: index == Self.crashReportsIndex)
            }
            policy
            if let onContinue {
                Button(action: onContinue) {
                    Text("Continue")
                        .frame(maxWidth: 400)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .vpn4tvReturnKey()
                .frame(maxWidth: .infinity)
                .padding(.top, 6)
                .accessibilityIdentifier("vpn4tv.dataNotice.continue")
            }
        }
        // A readable line on the iPad and the Mac (HIG, layout: the width of
        // text restricted for readability), not lines of a hundred letters.
        .frame(maxWidth: 670, alignment: .leading)
        .padding()
        .frame(maxWidth: .infinity)
    }

    // At the accessibility text sizes the symbol goes above its text, which
    // then keeps the whole width (HIG, typography: a stacked layout at large
    // sizes); the symbols only illustrate the titles.
    @ViewBuilder
    private func item(_ symbol: String, _ title: LocalizedStringKey, _ text: LocalizedStringKey, crashReports: Bool = false) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                itemSymbol(symbol)
                itemText(title, text, crashReports: crashReports)
            }
        } else {
            HStack(alignment: .top, spacing: 14) {
                itemSymbol(symbol)
                    .frame(width: 44)
                itemText(title, text, crashReports: crashReports)
            }
        }
    }

    private func itemSymbol(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.title3)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }

    private func itemText(_ title: LocalizedStringKey, _ text: LocalizedStringKey, crashReports: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            // VoiceOver's headings rotor goes from item to item.
            Text(title).font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(text).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            #if os(iOS)
                if crashReports {
                    crashReportsChoice
                }
            #endif
        }
    }

    #if os(iOS)
        /// VPN4TV: the way to withdraw consent to the crash reports (App
        /// Review 5.1.1(ii); ReportUploader.automaticUploadsEnabled): on the
        /// first screen one sentence that says where; in Settings, this
        /// screen's own place, the switch, on unless turned off, with what
        /// off means.
        @ViewBuilder private var crashReportsChoice: some View {
            if onContinue == nil {
                Toggle("Send Crash Reports", isOn: $sendsCrashReports)
                    .padding(.top, 4)
                    .onChangeCompat(of: sendsCrashReports) { value in
                        guard ReportUploader.automaticUploadsEnabled != value else { return }
                        ReportUploader.automaticUploadsEnabled = value
                    }
                Text("When off, reports stay on this device. Send to Support still sends the newest one with the log.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Sending them can be turned off in Settings › Data & Privacy.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    #endif

    // tvOS has no browser: the address, and its QR for a phone's camera once
    // the policy is chosen.
    @ViewBuilder private var policy: some View {
        #if os(tvOS)
            Button {
                showPolicyCode = true
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Privacy Policy")
                        Text(verbatim: "vpn4tv.com/privacy.html").font(.callout).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "lock.doc")
                }
            }
        #else
            Link(destination: Self.privacyPolicy) {
                // 44 pt high to tap (HIG, buttons), not the text's 21.
                Label("Privacy Policy", systemImage: "lock.doc")
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
        #endif
    }
}
