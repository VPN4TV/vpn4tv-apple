import Library
import SwiftUI
#if os(iOS)
    import UIKit
#endif

// VPN4TV: onboarding screen — show a QR to the Telegram bot + a typing code,
// poll the backend, and save the pushed config as the active profile.
public struct VPN4TVOnboardingView: View {
    @EnvironmentObject private var environments: ExtensionEnvironments
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @StateObject private var viewModel: VPN4TVOnboardingViewModel
    /// VPN4TV: keys that come by other ways than this screen.
    @ObservedObject private var arrivals = KeyArrivals.shared
    /// The screen itself is shown, not one pushed over it (paste, the local
    /// network), which closes it on its own.
    @State private var onScreen = false
    /// VPN4TV: where the App Store country buys the key in the app, the
    /// purchase comes first and the bot is the way to a key one already has
    /// (VPN4TVPurchaseSection; Android's inPlay).
    @ObservedObject private var billing = StoreBilling.shared
    #if os(tvOS)
        /// VPN4TV: the page with our proxy for Telegram stands in the bot's place (never two codes side by side: nobody
        /// would know which one is for what).
        @State private var showsProxy = false
        @FocusState private var proxyFocus: ProxyButton?
        private enum ProxyButton { case ask, back }
    #endif
    #if os(iOS)
        @State private var codeCopied = false
        @State private var copiedReset: Task<Void, Never>?
        /// VPN4TV: the key added or not, felt (VPN4TVHaptics).
        @State private var haptic = VPN4TVHapticTrigger()
    #endif

    /// `keysBefore`: the count of KeyArrivals when the one who opens the screen
    /// found no key; without it, the count now.
    public init(keysBefore: Int? = nil) {
        _viewModel = StateObject(wrappedValue: VPN4TVOnboardingViewModel(keysBefore: keysBefore))
    }

    /// VPN4TV: a key on its way by a link or from another app is being added
    /// as the bot's is.
    private var phase: VPN4TVOnboardingViewModel.Phase {
        arrivals.underWay > 0 && !viewModel.isDone ? .adding : viewModel.phase
    }

    private var qr: some View {
        ExternalQRCodeView(
            content: viewModel.telegramURL,
            foregroundColor: CGColor(gray: 0, alpha: 1),
            backgroundColor: CGColor(gray: 1, alpha: 1)
        )
    }

    private var codeText: some View {
        Text(verbatim: viewModel.codeDisplay)
            .font(.system(.title, design: .monospaced))
            .fontWeight(.bold)
            // One line always: a code broken over lines is misread.
            .lineLimit(1)
            .minimumScaleFactor(0.5)
        #if os(iOS)
            // VPN4TV: the code can be selected and copied (HIG, text views:
            // let people copy noneditable text), for the site or another
            // device's Telegram; the button under it copies it too.
            .textSelection(.enabled)
        #endif
    }

    #if os(iOS)
        /// VPN4TV: copies the code's digits, without the spaces that group
        /// them on screen; «Скопировано» for a moment, VoiceOver included.
        private var copyCodeButton: some View {
            Button {
                UIPasteboard.general.string = viewModel.code10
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
            .buttonStyle(.bordered)
            .font(.footnote)
        }
    #endif

    // VPN4TV: Android's wording: the code goes to the bot; the QR is for a
    // phone's camera (not Telegram's scanner); the code also works on the site.
    // Where the key is bought in the app, the way to the bot is the QR and the
    // button, whose link says that the person comes from the App Store. Found by
    // its name, the bot does not know it and offers its own subscription.
    private var sendCodeText: some View {
        (billing.buysInStore ? Text("Already have a key? Get it from Telegram") : Text("Send this code to @VPN4TV_Bot"))
            .font(.headline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
    }

    /// VPN4TV: what the key is for, in one neutral line under the title (HIG,
    /// managing accounts: a brief description of the reasons for the
    /// requirement, in the sign-in view); nothing about buying one.
    private var purposeText: some View {
        Text("You need a key to connect to VPN servers")
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
    }

    private var otherWaysText: some View {
        VStack(spacing: 4) {
            Text("or scan the QR with your phone")
            Text("or enter it at api.vpn4tv.com")
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
    }

    public var body: some View {
        scroller
        #if os(iOS)
            // VPN4TV: the task's name in the sheet's bar, beside its close
            // button, so it stays while the content scrolls.
            .navigationTitle(billing.buysInStore ? Text("Buy or Add a Key") : Text("Add Key"))
            .navigationBarTitleDisplayMode(.inline)
        #endif
            .task { await billing.refreshCountry() }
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
            .onChangeCompat(of: viewModel.isDone) { done in
                guard done else { return }
                // VPN4TV: the view model applied the new profile and scheduled its
                // updates; "Key added!" stays a moment, as on Android.
                Task {
                    try? await Task.sleep(nanoseconds: NSEC_PER_SEC)
                    dismiss()
                }
            }
            // VPN4TV: the outcome for VoiceOver, which the sheet's closing or
            // a line under the code would not tell (HIG, VoiceOver ›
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
            }
    }

    // VPN4TV: on the TV the form stands in the middle of the screen; a plain
    // ScrollView pins it to the top. It still scrolls when it does not fit.
    @ViewBuilder private var scroller: some View {
        #if os(tvOS)
            GeometryReader { proxy in
                ScrollView {
                    form.frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
            }
        #else
            ScrollView { form }
        #endif
    }

    private var form: some View {
        VStack(spacing: 20) {
            // On the iPhone and the iPad the bar has it, the line under it
            // comes first.
            #if os(iOS)
                purposeText
            #else
                VStack(spacing: 8) {
                    (billing.buysInStore ? Text("Buy or Add a Key") : Text("Add Key"))
                        .font(.title2).fontWeight(.bold)
                        .accessibilityAddTraits(.isHeader)
                    purposeText
                }
            #endif

            #if os(tvOS)
                if showsPurchase {
                    // VPN4TV: two columns, as Android's TV screen: the terms
                    // on the left, the bot's QR and code on the right.
                    HStack(alignment: .top, spacing: 60) {
                        // VPN4TV: the remote moves the focus in a straight
                        // line: from the middle of this column it did not
                        // reach «Close» in the middle of the screen, nor back.
                        purchase.frame(maxWidth: 760).focusSection()
                        VStack(spacing: 12) {
                            qr.frame(width: 220, height: 220)
                            sendCodeText
                            codeText
                            otherWaysText
                        }
                    }
                } else if let proxy = shownProxy {
                    proxyPage(proxy)
                } else {
                    HStack(alignment: .center, spacing: 40) {
                        qr.frame(width: 300, height: 300)
                        VStack(spacing: 12) {
                            sendCodeText
                            codeText
                            otherWaysText
                        }
                    }
                }
            #else
                if showsPurchase {
                    purchase
                    Divider().padding(.vertical, 4)
                }
                sendCodeText
                codeText
                #if os(iOS)
                    copyCodeButton
                #endif
                // VPN4TV: the Telegram app, else t.me in the browser: a tg://
                // link with no app to take it did nothing.
                Button {
                    open(viewModel.telegramDeepLink, else: viewModel.telegramWebURL)
                } label: {
                    // VPN4TV: where the key is bought in the app, the bot
                    // sets up a key one already has (Android: «Настроить
                    // удобно через Телеграм»).
                    if billing.buysInStore {
                        Label("Set Up Conveniently via Telegram", systemImage: "paperplane.fill")
                    } else {
                        Label("Open Telegram", systemImage: "paperplane.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                // VPN4TV: the server names the proxy some seconds after the screen has opened: its place is kept, so
                // that nothing moves under a finger. Without the Telegram app: the page that says what it is.
                Button {
                    guard let proxy = viewModel.proxy else { return }
                    open(proxy.link, else: proxy.page(viewModel.code10))
                } label: {
                    Label("Telegram won't open? Use our proxy", systemImage: "shield.lefthalf.filled")
                }
                .buttonStyle(.bordered)
                .font(.footnote)
                .opacity(viewModel.proxy == nil ? 0 : 1)
                .disabled(viewModel.proxy == nil)
                .accessibilityHidden(viewModel.proxy == nil)
                otherWaysText
                qr.frame(width: 200, height: 200)
            #endif

            // VPN4TV: the app's green and red: the system's read 2.2:1 and
            // 3.6:1 as text on the light sheet.
            if !viewModel.userName.isEmpty {
                Label(viewModel.userName, systemImage: "person.crop.circle.badge.checkmark")
                    .foregroundStyle(Color.vpn4tvSuccess)
            }
            phaseView
            if viewModel.showLanFallback, phase != .adding, !viewModel.isDone {
                fallback
            }
            // VPN4TV: tvOS looks for the way out in the content, not on the top
            // bar (HIG, modality); Back on the remote closes it too.
            #if os(tvOS)
                HStack(spacing: 40) {
                    if viewModel.proxy != nil, shownProxy == nil, !showsPurchase, phase != .adding, !viewModel.isDone {
                        Button("Telegram won't open?") { showsProxy = true }
                            .focused($proxyFocus, equals: .ask)
                    }
                    Button("Close") { dismiss() }
                }
                .frame(maxWidth: .infinity)
                .focusSection()
                .padding(.top, 16)
            #endif
        }
        .padding()
    }

    #if os(tvOS)
        private var shownProxy: TelegramProxy? {
            showsProxy && phase != .adding && !viewModel.isDone ? viewModel.proxy : nil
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

    /// VPN4TV: the purchase is offered until a key is on its way in.
    private var showsPurchase: Bool {
        billing.buysInStore && phase != .adding && !viewModel.isDone
    }

    private var purchase: some View {
        VPN4TVPurchaseSection { _ in
            viewModel.finishedByPurchase()
        }
    }

    @ViewBuilder private var phaseView: some View {
        switch phase {
        case .waiting:
            HStack(spacing: 10) {
                ProgressView()
                Text("Waiting for the Telegram bot…")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.top, 8)
        case .adding:
            VStack(spacing: 8) {
                ProgressView()
                Text("Adding the key…")
                    .font(.headline)
                if !viewModel.statusText.isEmpty {
                    Text(verbatim: viewModel.statusText)
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.top, 8)
        case .done:
            Label("Key added!", systemImage: "checkmark.circle.fill")
                .font(.headline)
                .foregroundStyle(Color.vpn4tvSuccess)
                .padding(.top, 8)
        case let .failed(message):
            VStack(spacing: 6) {
                Label("Couldn't Add the Key", systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(Color.vpn4tvFailure)
                Text(verbatim: message)
                    .font(.footnote).foregroundStyle(Color.vpn4tvFailure)
                    .multilineTextAlignment(.center)
                Text("Ask @VPN4TV_Bot for the key again.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.top, 8)
        }
    }

    // VPN4TV: Android's fallback after the server could not be reached three
    // times: a real way out, LAN import on tvOS and paste on iOS and the Mac,
    // inside this sheet; a key added there closes it.
    private var fallback: some View {
        VStack(spacing: 10) {
            Text("Telegram unavailable? Add a key another way:")
                .font(.footnote).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            #if os(tvOS)
                NavigationLink {
                    LanImportView(onImported: { dismiss() })
                        .environmentObject(environments)
                } label: {
                    Label("Add over Local Network", systemImage: "network")
                }
                .buttonStyle(.bordered)
            #else
                NavigationLink {
                    PasteImportView(onImported: { dismiss() })
                        .environmentObject(environments)
                } label: {
                    Label("Paste a Key or Link", systemImage: "doc.on.clipboard")
                }
                .buttonStyle(.bordered)
            #endif
        }
        .padding(.top, 8)
    }

    #if !os(tvOS)
        private func open(_ link: String, else web: String) {
            guard let url = URL(string: link) else { return }
            openURL(url) { accepted in
                if !accepted, let webURL = URL(string: web) {
                    openURL(webURL)
                }
            }
        }
    #endif
}
