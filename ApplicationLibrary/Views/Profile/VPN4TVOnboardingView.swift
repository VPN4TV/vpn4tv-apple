import Library
import SwiftUI
#if os(iOS)
    import UIKit
#elseif os(macOS)
    import AppKit
#endif

// VPN4TV: the page for a key. Two parts on one page, on every device: buy one
// in the App Store (VPN4TVPurchaseSection), or bring the one a person has: from
// the Telegram bot (the QR, the code, the button), by a link or as text. Who
// has a key already must not think that it is to be paid for again (HIG, in-app
// purchase: «provide a sign-in option so people don't think they have to pay
// multiple times»), so both parts are in sight. How they stand: KeyPageLayout.
// The page polls the backend and saves the pushed config as the active profile.
public struct VPN4TVOnboardingView: View {
    @EnvironmentObject private var environments: ExtensionEnvironments
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @StateObject private var viewModel: VPN4TVOnboardingViewModel
    /// VPN4TV: the prices and a purchase under way: the page's own, so that
    /// they stay when it is laid out anew (a phone turned, a window resized).
    @StateObject private var purchase = VPN4TVPurchaseModel()
    /// VPN4TV: the key of ours that is here already, if there is one.
    @StateObject private var ownKeyHere = VPN4TVOwnKeyModel()
    @Environment(\.vpn4tvHomeRouter) private var homeRouter
    /// VPN4TV: keys that come by other ways than this screen.
    @ObservedObject private var arrivals = KeyArrivals.shared
    /// The screen itself is shown, not one pushed over it (paste, the local
    /// network), which closes it on its own.
    @State private var onScreen = false
    /// VPN4TV: where the App Store country buys the key in the app, the
    /// purchase comes first and the bot is the way to a key one already has
    /// (VPN4TVPurchaseSection; Android's inPlay).
    @ObservedObject private var billing = StoreBilling.shared
    /// The person went for the key to the bot, or took the code for another
    /// device: only then does the page say that it waits for the bot.
    @State private var askedBot = false
    #if os(tvOS)
        /// VPN4TV: the page with our proxy for Telegram stands in the bot's place (never two codes side by side: nobody
        /// would know which one is for what).
        @State private var showsProxy = false
        @FocusState private var proxyFocus: ProxyButton?
        private enum ProxyButton { case ask, back }
    #else
        /// The QR and the code for Telegram on another device, where the page
        /// has no room for them (KeyPageLayout.showsCode).
        @State private var showsCode = false
        @State private var codeCopied = false
        @State private var copiedReset: Task<Void, Never>?
    #endif
    #if os(iOS)
        /// VPN4TV: the key added or not, felt (VPN4TVHaptics).
        @State private var haptic = VPN4TVHapticTrigger()
    #endif

    /// `keysBefore`: the count of KeyArrivals when the one who opens the screen
    /// found no key; without it, the count now.
    public init(keysBefore: Int? = nil) {
        _viewModel = StateObject(wrappedValue: VPN4TVOnboardingViewModel(keysBefore: keysBefore))
    }

    /// The sheet the page is laid out for where a sheet has a size of its own
    /// (the iPad, the Mac): wide enough for the two parts side by side.
    public static var sheetSize: PlatformSheetSize {
        StoreBilling.shared.buysInStore
            ? PlatformSheetSize(minWidth: 780, minHeight: 560, isSizedOnPad: true)
            : PlatformSheetSize(minWidth: 520, minHeight: 500)
    }

    /// VPN4TV: a key on its way by a link or from another app is being added
    /// as the bot's is.
    private var phase: VPN4TVOnboardingViewModel.Phase {
        arrivals.underWay > 0 && !viewModel.isDone ? .adding : viewModel.phase
    }

    /// The key is on its way in, or has come: the page has nothing to offer.
    private var isSettled: Bool {
        phase == .adding || viewModel.isDone
    }

    // MARK: - the page

    public var body: some View {
        // VPN4TV: one container around both states: the page on its own in an
        // `if` would disappear when a key comes, which stops the polls.
        ZStack {
            #if os(tvOS)
                tvPage
            #else
                if isSettled {
                    outcome
                        .padding()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    GeometryReader { proxy in
                        page(KeyPageLayout(room: proxy.size, isLargeText: dynamicTypeSize.isAccessibilitySize))
                    }
                }
            #endif
        }
        #if os(iOS)
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        // VPN4TV: the task's name in the sheet's bar, beside its close
        // button, so it stays while the content scrolls.
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await billing.refreshCountry() }
        .task { await ownKeyHere.find() }
        // VPN4TV: while a key is being added the sheet stays (the import would
        // go on without it, but the result would not be seen).
        .interactiveDismissDisabled(phase == .adding)
        .onAppear {
            onScreen = true
            // The bot's links and the polls say that the key is bought here.
            viewModel.inStore = billing.buysInStore
            viewModel.start(environments: environments)
            viewModel.keysCame(arrivals.count)
        }
        .onDisappear {
            onScreen = false
            viewModel.stop()
        }
        .onReceive(arrivals.$count) { count in
            if onScreen {
                viewModel.keysCame(count)
            }
        }
        .onChangeCompat(of: purchase.keyAdded) { added in
            if added { viewModel.finishedByPurchase() }
        }
        .onChangeCompat(of: viewModel.isDone) { done in
            guard done else { return }
            // VPN4TV: the view model applied the new profile and scheduled its
            // updates; "Key added!" stays a moment, as on Android.
            Task {
                try? await Task.sleep(nanoseconds: NSEC_PER_SEC)
                dismiss()
            }
        }
        #if !os(tvOS)
        .onChangeCompat(of: isSettled) { settled in
            // What popped up goes with the page under it.
            if settled { showsCode = false }
        }
        #endif
        // VPN4TV: the outcome for VoiceOver, which the sheet's closing or
        // a line on the page would not tell (HIG, VoiceOver ›
        // navigation: report changes).
        .onChangeCompat(of: viewModel.phase) { phase in
            switch phase {
            case .done:
                VPN4TVAccessibility.announce(String(localized: "Key added!"))
                #if os(iOS)
                    haptic.play(.success)
                #endif
            case .failed:
                VPN4TVAccessibility.announce(String(localized: "Couldn't Add the Key"))
                #if os(iOS)
                    haptic.play(.error)
                #endif
            default:
                break
            }
        }
        #if os(iOS)
        .vpn4tvHaptics(haptic)
        #endif
        .onChangeCompat(of: scenePhase) { phase in
            #if os(iOS)
                // VPN4TV: the trip to the bot in Telegram (enterBackground).
                switch phase {
                case .background: viewModel.enterBackground()
                case .active: viewModel.enterForeground()
                default: break
                }
            #else
                if phase == .active { viewModel.pokeOnResume() }
            #endif
            // Prices that did not come: the person may have been away for the
            // network.
            if phase == .active, billing.buysInStore, purchase.failure != nil { purchase.load() }
        }
    }

    private func refreshAndConnect() {
        Task {
            guard await ownKeyHere.refresh(environments: environments) else { return }
            dismiss()
            // Home connects as its own button does; a VPN that is on goes on
            // with the refreshed key.
            (homeRouter ?? .shared).open(.connect)
        }
    }

    private var title: Text {
        billing.buysInStore ? Text("Buy or Add a Key") : Text("Add Key")
    }

    #if !os(tvOS)
        @ViewBuilder private func page(_ layout: KeyPageLayout) -> some View {
            if !billing.buysInStore {
                // The Mac build from outside the App Store: the bot and a pasted
                // key, nothing to buy.
                ScrollView {
                    VStack(spacing: 16) {
                        #if os(macOS)
                            heading
                        #endif
                        purposeText
                        failure
                        ownKey(layout)
                    }
                    .padding(.horizontal, layout.margin)
                    .padding(.vertical)
                }
                .vpn4tvBouncesWhenNeeded()
            } else if layout.isSideBySide {
                VStack(spacing: 12) {
                    #if os(macOS)
                        heading.padding(.top, 20)
                    #endif
                    failure
                        .padding(.horizontal, layout.margin)
                    HStack(alignment: .top, spacing: 0) {
                        ScrollView {
                            VPN4TVPurchaseSection(model: purchase)
                                .padding(.leading, layout.margin)
                                .padding(.trailing, KeyPageLayout.gap / 2)
                                .padding(.bottom, 12)
                        }
                        ScrollView {
                            ownKey(layout)
                                .padding(.leading, KeyPageLayout.gap / 2)
                                .padding(.trailing, layout.margin)
                                .padding(.bottom, 12)
                        }
                    }
                    .vpn4tvBouncesWhenNeeded()
                }
            } else {
                ScrollView {
                    VStack(spacing: layout.showsCode ? 40 : layout.isTight ? 18 : 24) {
                        VStack(spacing: 12) {
                            #if os(macOS)
                                heading
                            #endif
                            failure
                            VPN4TVPurchaseSection(model: purchase, isTight: layout.isTight)
                        }
                        ownKey(layout)
                    }
                    .padding(.horizontal, layout.margin)
                    .padding(.bottom, 8)
                }
                .vpn4tvBouncesWhenNeeded()
            }
        }
    #endif

    private var heading: some View {
        title
            .font(.title2).fontWeight(.bold)
            .accessibilityAddTraits(.isHeader)
    }

    /// VPN4TV: what the key is for, in one neutral line (HIG, managing
    /// accounts: a brief description of the reasons for the requirement, in the
    /// sign-in view). Where the key is sold the line under «Buy in the App
    /// Store» says it.
    private var purposeText: some View {
        Text("You need a key to connect to VPN servers")
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
    }

    // MARK: - one's own key

    #if !os(tvOS)
        /// VPN4TV: the key a person has: from the bot, or pasted.
        private func ownKey(_ layout: KeyPageLayout) -> some View {
            VStack(alignment: .leading, spacing: layout.spacing) {
                if billing.buysInStore {
                    Text("Already have a subscription or your own key?")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VPN4TVOwnKeyHint(model: ownKeyHere, refresh: refreshAndConnect)
                if viewModel.showLanFallback {
                    // VPN4TV: Android's fallback after the server could not be
                    // reached three times: the other way is right here.
                    Text("Telegram unavailable? Add a key another way.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if layout.hasButtonsInRow {
                    HStack(spacing: 10) {
                        telegramButton(layout)
                        pasteButton("Paste a Key", layout)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    telegramButton(layout)
                    pasteButton("Paste a Key or Link", layout)
                }
                if layout.showsCode || !billing.buysInStore {
                    codeCard(isWide: !dynamicTypeSize.isAccessibilitySize)
                } else {
                    otherDeviceButton(layout)
                }
                VStack(spacing: layout.spacing) {
                    status
                    proxyButton
                }
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        // VPN4TV: the Telegram app, else t.me in the browser: a tg:// link with
        // no app to take it did nothing. Beside the prices it is as quiet as
        // «Paste»; where nothing is sold, the bot is the way to a key.
        @ViewBuilder private func telegramButton(_ layout: KeyPageLayout) -> some View {
            let button = Button {
                askedBot = true
                open(viewModel.telegramDeepLink, else: viewModel.telegramWebURL)
            } label: {
                wayLabel(Text("Open Telegram"), layout)
            }
            .controlSize(.large)
            .accessibilityIdentifier("vpn4tv.openTelegram")
            if billing.buysInStore {
                button.buttonStyle(.bordered).tint(.accentColor)
            } else {
                button.buttonStyle(.borderedProminent)
            }
        }

        /// VPN4TV: a link or a key as text, always at hand (it was offered only
        /// after the server could not be reached); a key added there closes
        /// this page.
        private func pasteButton(_ name: LocalizedStringKey, _ layout: KeyPageLayout) -> some View {
            NavigationLink {
                PasteImportView(onImported: { dismiss() })
                    .environmentObject(environments)
            } label: {
                wayLabel(Text(name), layout)
            }
            .buttonStyle(.bordered)
            // A fill of its own colour: grey, the system's own, reads as
            // «off» beside the white rows.
            .tint(.accentColor)
            .controlSize(.large)
            .accessibilityIdentifier("vpn4tv.pasteKey")
        }

        private func wayLabel(_ name: Text, _ layout: KeyPageLayout) -> some View {
            name
                .fontWeight(.medium)
                .multilineTextAlignment(.center)
                // A little lower than the system's large button on a small
                // phone, and still 44 points.
                .padding(.vertical, layout.isTight ? -3 : 0)
                .frame(maxWidth: .infinity, maxHeight: layout.hasButtonsInRow ? .infinity : nil)
        }

        /// VPN4TV: the QR and the code for a Telegram that is on another device:
        /// few need them on a phone, so they pop up over the page. Where the
        /// system has no popover for a phone (before iOS 16.4), and with text
        /// too large for one, they open under the button.
        @ViewBuilder private func otherDeviceButton(_ layout: KeyPageLayout) -> some View {
            let popsUp = Self.hasPopover && !dynamicTypeSize.isAccessibilitySize
            Button {
                askedBot = true
                showsCode.toggle()
            } label: {
                Text("Telegram on Another Device")
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, minHeight: layout.isTight ? 30 : 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("vpn4tv.otherDevice")
            .popover(isPresented: popsUp ? $showsCode : .constant(false)) {
                codePopover(layout)
                    .vpn4tvStaysPopover()
            }
            if showsCode, !popsUp {
                codeCard(isWide: false)
            }
        }

        private static var hasPopover: Bool {
            if #available(iOS 16.4, macOS 13.3, *) { true } else { false }
        }

        /// The card on the page: the QR beside the code.
        private func codeCard(isWide: Bool) -> some View {
            Group {
                if isWide {
                    // The QR brings a white margin of its own.
                    HStack(spacing: 6) {
                        qr.frame(width: 132, height: 132)
                        codeTexts(.leading, showsName: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, -8)
                } else {
                    VStack(spacing: 12) {
                        qr.frame(width: 180, height: 180)
                        codeTexts(.center, showsName: false)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(14)
            .vpn4tvCard()
        }

        private func codePopover(_ layout: KeyPageLayout) -> some View {
            Group {
                if layout.isLow {
                    HStack(spacing: 16) {
                        qr.frame(width: 150, height: 150)
                        codeTexts(.leading, showsName: false)
                            .frame(width: 230, alignment: .leading)
                    }
                } else {
                    VStack(spacing: 12) {
                        qr.frame(width: 190, height: 190)
                        codeTexts(.center, showsName: false)
                            .frame(width: 236)
                    }
                }
            }
            .padding(18)
        }

        // VPN4TV: the QR is for a phone's camera (not Telegram's scanner); the
        // code works on the site. Where the key is bought in the app the code is
        // not for the bot itself: the bot found by its name does not know that
        // the person comes from the App Store and offers its own subscription.
        private func codeTexts(_ side: HorizontalAlignment, showsName: Bool) -> some View {
            VStack(alignment: side, spacing: 8) {
                if !billing.buysInStore {
                    Text("Send this code to @VPN4TV_Bot")
                        .font(.headline)
                } else if showsName {
                    Text("Telegram on Another Device")
                        .font(.headline)
                }
                if billing.buysInStore {
                    Text("Scan the QR code with a phone, or enter this code at api.vpn4tv.com")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                codeText
                if !billing.buysInStore {
                    Text("or scan the QR with your phone")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("if you already have a key, enter the code at api.vpn4tv.com")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                copyCodeButton
            }
            .multilineTextAlignment(side == .leading ? .leading : .center)
            .fixedSize(horizontal: false, vertical: true)
        }

        /// VPN4TV: copies the code's digits, without the spaces that group
        /// them on screen; «Скопировано» for a moment, VoiceOver included.
        private var copyCodeButton: some View {
            Button {
                #if os(iOS)
                    UIPasteboard.general.string = viewModel.code10
                #else
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(viewModel.code10, forType: .string)
                #endif
                withAnimation { codeCopied = true }
                VPN4TVAccessibility.announce(String(localized: "Copied"))
                copiedReset?.cancel()
                copiedReset = Task {
                    try? await Task.sleep(nanoseconds: 2 * NSEC_PER_SEC)
                    guard !Task.isCancelled else { return }
                    withAnimation { codeCopied = false }
                }
            } label: {
                if codeCopied {
                    Label("Copied", systemImage: "checkmark")
                } else {
                    Label("Copy Code", systemImage: "doc.on.doc")
                }
            }
            .buttonStyle(.borderless)
            .font(.footnote)
        }

        // VPN4TV: the server names the proxy some seconds after the page has opened: last on the page, it moves nothing
        // under a finger when it comes. Without the Telegram app: the page that says what it is.
        @ViewBuilder private var proxyButton: some View {
            if let proxy = viewModel.proxy {
                Button {
                    askedBot = true
                    open(proxy.link, else: proxy.page(viewModel.code10))
                } label: {
                    Label("Telegram won't open? Use our proxy", systemImage: "shield.lefthalf.filled")
                }
                .buttonStyle(.borderless)
                .font(.footnote)
            }
        }

        private func open(_ link: String, else web: String) {
            guard let url = URL(string: link) else { return }
            openURL(url) { accepted in
                if !accepted, let webURL = URL(string: web) {
                    openURL(webURL)
                }
            }
        }
    #endif

    private var qr: some View {
        ExternalQRCodeView(
            content: viewModel.telegramURL,
            foregroundColor: CGColor(gray: 0, alpha: 1),
            backgroundColor: CGColor(gray: 1, alpha: 1)
        )
    }

    private var codeText: some View {
        Text(verbatim: viewModel.codeDisplay)
        #if os(tvOS)
            // Beside the prices there is less room for it.
            .font(.system(billing.buysInStore ? .title2 : .title, design: .monospaced))
        #else
            .font(.system(.title3, design: .monospaced))
        #endif
            .fontWeight(.bold)
            // One line always: a code broken over lines is misread.
            .lineLimit(1)
            .minimumScaleFactor(0.5)
        #if !os(tvOS)
            // VPN4TV: the code can be selected and copied (HIG, text views:
            // let people copy noneditable text), for the site or another
            // device's Telegram; the button under it copies it too.
            .textSelection(.enabled)
        #endif
    }

    // MARK: - what is going on

    /// Who the bot has met, and that the page waits for the key.
    @ViewBuilder private var status: some View {
        // VPN4TV: the app's green and red: the system's read 2.2:1 and
        // 3.6:1 as text on the light sheet.
        if !viewModel.userName.isEmpty {
            Label(viewModel.userName, systemImage: "person.crop.circle.badge.checkmark")
                .foregroundStyle(Color.vpn4tvSuccess)
        }
        if askedBot || !viewModel.userName.isEmpty || !billing.buysInStore {
            HStack(spacing: 10) {
                ProgressView()
                #if !os(tvOS)
                    .controlSize(.small)
                #endif
                Text("Waiting for the Telegram bot…")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    /// The key is being added, or is in: the whole page is about it.
    private var outcome: some View {
        VStack(spacing: 14) {
            if viewModel.isDone {
                Label("Key added!", systemImage: "checkmark.circle.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color.vpn4tvSuccess)
            } else {
                ProgressView()
                #if !os(tvOS)
                    .controlSize(.large)
                #endif
                Text("Adding the key…")
                    .font(.headline)
                // The download's attempts.
                if !viewModel.statusText.isEmpty {
                    Text(verbatim: viewModel.statusText)
                        .font(.footnote).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
        }
    }

    /// The bot's key did not go in: said first on the page, above what can be
    /// done about it.
    @ViewBuilder private var failure: some View {
        if case let .failed(message) = phase {
            VStack(alignment: .leading, spacing: 4) {
                Label("Couldn't Add the Key", systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(Color.vpn4tvFailure)
                Text(verbatim: message)
                    .font(.footnote).foregroundStyle(Color.vpn4tvFailure)
                // In the App Store's build never the bot's name (codeTexts).
                (billing.buysInStore ? Text("Ask the Telegram bot for the key again.") : Text("Ask @VPN4TV_Bot for the key again."))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(14)
            .vpn4tvCard()
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: - the TV

    #if os(tvOS)
        // VPN4TV: on the TV the page stands in the middle of the screen; a plain
        // ScrollView pins it to the top. It still scrolls when it does not fit.
        private var tvPage: some View {
            GeometryReader { proxy in
                ScrollView {
                    VStack(spacing: 24) {
                        VStack(spacing: 8) {
                            heading
                            if !billing.buysInStore { purposeText }
                        }
                        if isSettled {
                            outcome.padding(.vertical, 60)
                        } else {
                            failure.frame(maxWidth: 1100)
                            if billing.buysInStore {
                                tvColumns
                            } else if showsProxy, let proxy = viewModel.proxy {
                                proxyPage(proxy)
                            } else {
                                tvCode
                            }
                        }
                        // VPN4TV: tvOS looks for the way out in the content, not on the top
                        // bar (HIG, modality); Back on the remote closes it too.
                        HStack(spacing: 40) {
                            if viewModel.proxy != nil, !showsProxy, !billing.buysInStore, !isSettled {
                                Button("Telegram won't open?") { showsProxy = true }
                                    .focused($proxyFocus, equals: .ask)
                            }
                            Button("Close") { dismiss() }
                        }
                        .frame(maxWidth: .infinity)
                        .focusSection()
                    }
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
            }
        }

        /// VPN4TV: two columns, as Android's TV screen: the terms on the left,
        /// one's own key on the right, its QR large enough for a phone held at
        /// the sofa. The remote moves the focus in a straight line: each column
        /// and the row under them are sections of their own, or the focus did
        /// not reach «Close» in the middle of the screen, nor came back.
        private var tvColumns: some View {
            HStack(alignment: .center, spacing: 90) {
                VPN4TVPurchaseSection(model: purchase)
                    .frame(maxWidth: 820)
                    .focusSection()
                VStack(spacing: 18) {
                    Text("Already have a subscription or your own key?")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                        .multilineTextAlignment(.center)
                    VPN4TVOwnKeyHint(model: ownKeyHere, refresh: refreshAndConnect)
                    qr.frame(width: ownKeyHere.key == nil ? 340 : 240, height: ownKeyHere.key == nil ? 340 : 240)
                    Text("Scan the QR code with a phone, or enter this code at api.vpn4tv.com")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    codeText
                    status
                    lanButton
                }
                .frame(maxWidth: 760)
                .focusSection()
            }
        }

        /// Where nothing is sold: the code for the bot alone.
        private var tvCode: some View {
            HStack(alignment: .center, spacing: 60) {
                qr.frame(width: 340, height: 340)
                VStack(spacing: 14) {
                    Text("Send this code to @VPN4TV_Bot")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    codeText
                    VStack(spacing: 4) {
                        Text("or scan the QR with your phone")
                        Text("if you already have a key, enter the code at api.vpn4tv.com")
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    status
                    VPN4TVOwnKeyHint(model: ownKeyHere, refresh: refreshAndConnect)
                    lanButton
                }
                .multilineTextAlignment(.center)
            }
            .focusSection()
        }

        /// VPN4TV: a key from a phone's browser on the same network, always at
        /// hand; a key added there closes this page.
        private var lanButton: some View {
            NavigationLink {
                LanImportView(onImported: { dismiss() })
                    .environmentObject(environments)
            } label: {
                Label("Add over Local Network", systemImage: "network")
            }
        }

        /// VPN4TV: the QR of the page with our proxy, and what to do with it. Back on the remote returns to the code.
        private func proxyPage(_ proxy: TelegramProxy) -> some View {
            HStack(alignment: .center, spacing: 60) {
                ExternalQRCodeView(
                    content: proxy.page(viewModel.code10),
                    foregroundColor: CGColor(gray: 0, alpha: 1),
                    backgroundColor: CGColor(gray: 1, alpha: 1)
                )
                .frame(width: 300, height: 300)
                VStack(alignment: .leading, spacing: 20) {
                    Text("Proxy for Telegram")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Text("Scan the QR code with your phone and open the page. The button on it turns on our proxy in Telegram. Then come back to the code for the bot.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("Back to the Code") { closeProxy() }
                        .focused($proxyFocus, equals: .back)
                }
                .frame(maxWidth: 760, alignment: .leading)
            }
            .onAppear { proxyFocus = .back }
            .onExitCommand { closeProxy() }
        }

        private func closeProxy() {
            showsProxy = false
            Task { proxyFocus = .ask }
        }
    #endif
}
