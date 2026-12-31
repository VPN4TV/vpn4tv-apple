import Combine
import Library
import StoreKit
import SwiftUI

// VPN4TV: the key bought in the App Store, on the add-key screen where the
// App Store country buys there (StoreBilling.buysInStore): a button per term
// with its price in the buyer's currency, the trial when the App Store gives
// one, and the terms of renewal. The purchase goes through the App Store's
// own sheet; the key comes from the head and is added like one from the bot
// (`onKeyAdded`). After Android's PlayPurchaseSection.
//
// What the App Store asks of a subscription's screen (App Review 3.1.2(c) and
// «Clearly describing subscriptions», read 2026-12-13): the name, the term and
// what it gives; the full price of a renewal as the most prominent price; the
// length of the free trial and the price after it; a way to restore
// purchases; links to the terms of use and the privacy policy.
public struct VPN4TVPurchaseSection: View {
    /// Apple's standard licence agreement: the terms of use of an app that
    /// sets none of its own in App Store Connect.
    public static let termsOfUse = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
    /// The App Store's page of this Apple account's subscriptions.
    public static let manageSubscriptions = URL(string: "https://apps.apple.com/account/subscriptions")!

    @ObservedObject private var billing = StoreBilling.shared
    private let onKeyAdded: (String) -> Void

    @State private var plans: [StoreBilling.Plan]?
    @State private var failure: String?
    @State private var message: String?
    @State private var busy = false
    @State private var subscribed = false

    public init(onKeyAdded: @escaping (String) -> Void) {
        self.onKeyAdded = onKeyAdded
    }

    public var body: some View {
        VStack(spacing: 10) {
            Text("Buy in the App Store")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text("A subscription gives a key to VPN4TV servers for the number of devices shown.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            // A subscription in force: a term chosen here replaces it, said
            // before the App Store's sheet opens.
            if subscribed {
                Text("You already have a subscription. The term you choose replaces it by the App Store's rules.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            offers
            if let message {
                Text(verbatim: message)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .task { await load() }
        .onReceive(billing.events) { handle($0) }
    }

    @ViewBuilder private var offers: some View {
        if let failure {
            Text(String(format: String(localized: "Buying in the App Store is not available right now: %@"), failure))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            restoreButton
        } else if let plans {
            ForEach(plans) { plan in
                Button {
                    buy(plan)
                } label: {
                    VStack(spacing: 2) {
                        Text(verbatim: "\(Self.termName(plan.term)) · \(plan.price)")
                            .font(.headline)
                        Text(verbatim: Self.details(plan))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    #if !os(tvOS)
                        .padding(.vertical, 4)
                    #endif
                }
                #if !os(tvOS)
                .buttonStyle(.bordered)
                #endif
                .disabled(busy)
            }
            Text("The subscription renews by itself at the price shown until you cancel it in your Apple account's subscriptions. A free trial is given once per Apple account.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            restoreButton
            legalLinks
        } else {
            ProgressView()
        }
    }

    private var restoreButton: some View {
        Button("Restore Purchases") {
            guard !busy else { return }
            busy = true
            message = nil
            Task {
                let found = await billing.restoreByHand()
                busy = false
                switch found {
                case let .added(name): onKeyAdded(name)
                case .alreadyThere: tell(String(localized: "The key of your subscription is already in the app."))
                case .nothing: tell(String(localized: "No purchases found on this Apple account."))
                case .notChecked: tell(String(localized: "Couldn't check your purchases. Try again later."))
                case let .failed(why): tell(why)
                }
            }
        }
        #if !os(tvOS)
        .buttonStyle(.borderless)
        .font(.footnote)
        #endif
        .disabled(busy)
    }

    // tvOS has no browser: the addresses, as the data notice gives its own.
    @ViewBuilder private var legalLinks: some View {
        #if os(tvOS)
            VStack(spacing: 2) {
                Text("Terms of Use: apple.com/legal/internet-services/itunes/dev/stdeula")
                Text("Privacy Policy: vpn4tv.com/privacy.html")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        #else
            HStack(spacing: 16) {
                Link("Terms of Use", destination: Self.termsOfUse)
                Link("Privacy Policy", destination: VPN4TVDataNoticeView.privacyPolicy)
            }
            .font(.footnote)
        #endif
    }

    private func load() async {
        await billing.refreshCountry()
        switch await billing.plans() {
        case let .success(list): plans = list
        case let .failure(error): failure = error.localizedDescription
        }
        subscribed = await billing.isSubscribed()
        // A purchase made earlier on this Apple account (another device, a
        // reinstall) comes back by itself.
        await billing.restore(force: true, announce: true)
    }

    private func buy(_ plan: StoreBilling.Plan) {
        guard !busy else { return }
        busy = true
        message = nil
        Task { await billing.buy(plan) }
    }

    private func handle(_ event: StoreBilling.Event) {
        if case .processing = event {
            // Paid; the buttons stay off until the key is in.
            message = String(localized: "Adding the key…")
            return
        }
        busy = false
        switch event {
        case .processing:
            break
        case let .keyAdded(name):
            onKeyAdded(name)
        case .pending:
            message = String(localized: "The payment is waiting for approval. The key will appear when the App Store confirms it.")
        case .cancelled:
            message = nil
        case let .failed(why):
            message = why
        }
        if let message { VPN4TVAccessibility.announce(message) }
    }

    private func tell(_ text: String) {
        message = text
        VPN4TVAccessibility.announce(text)
    }

    static func termName(_ term: StorePlans.Term?) -> String {
        switch term {
        case .week: String(localized: "Week")
        case .month: String(localized: "Month")
        case .halfYear: String(localized: "6 Months")
        case .year: String(localized: "Year")
        case nil: String(localized: "Subscription")
        }
    }

    /// «3 days free first · 3 devices», or the devices alone without a trial.
    static func details(_ plan: StoreBilling.Plan) -> String {
        let devices = String(localized: "\(plan.devices) devices")
        guard plan.trialDays > 0 else { return devices }
        return String(localized: "\(plan.trialDays) days free first") + " · " + devices
    }

    /// The key's own row in the key list: the way to the App Store's page of
    /// the subscription (renewal, payment method, cancelling). iOS has the
    /// system's sheet; the Mac opens the App Store's page; the Apple TV has
    /// neither, so it is told where to go.
    @MainActor
    public static func manage(openURL: OpenURLAction) async -> String? {
        #if os(iOS)
            let scene = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first { $0.activationState == .foregroundActive }
            if let scene, (try? await AppStore.showManageSubscriptions(in: scene)) != nil {
                return nil
            }
            openURL(manageSubscriptions)
            return nil
        #elseif os(macOS)
            openURL(manageSubscriptions)
            return nil
        #else
            return String(localized: "Manage the subscription in Settings on this Apple TV: Users and Accounts, your name, Subscriptions. Or on your iPhone.")
        #endif
    }
}
