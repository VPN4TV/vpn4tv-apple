import Library
import StoreKit
import SwiftUI

// VPN4TV: the key bought in the App Store, on the add-key screen where the
// App Store country buys there (StoreBilling.buysInStore): a button per term
// with its price in the buyer's currency, the trial when the App Store gives
// one, and the terms of renewal. The purchase goes through the App Store's
// own sheet; the key comes from the head and is added like one from the bot
// (VPN4TVPurchaseModel.keyAdded). After Android's PlayPurchaseSection.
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

    @ObservedObject private var model: VPN4TVPurchaseModel
    /// A low screen (a small phone): rows a little lower, smaller links.
    private let isTight: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// VPN4TV: on the TV a step smaller than the system's names would give, so
    /// that the whole part stands between the title and «Close» without
    /// scrolling; the smallest, 23 points, is the least for a TV (HIG,
    /// typography).
    private enum Fonts {
        #if os(tvOS)
            static let line = Font.caption
            static let term = Font.callout.weight(.semibold)
            static let details = Font.caption2
            static let price = Font.headline.weight(.bold)
            static let fine = Font.caption2
        #else
            static let line = Font.footnote
            static let term = Font.headline
            static let details = Font.footnote
            static let price = Font.title3.weight(.bold)
            static let fine = Font.caption
        #endif
    }

    public init(model: VPN4TVPurchaseModel, isTight: Bool = false) {
        self.model = model
        self.isTight = isTight
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: isTight ? 8 : 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Buy in the App Store")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text("A subscription gives a key to VPN4TV servers for the number of devices shown.")
                    .font(Fonts.line)
                    .foregroundStyle(.secondary)
                // A subscription in force: a term chosen here replaces it, said
                // before the App Store's sheet opens.
                if model.subscribed {
                    Text("You already have a subscription. The term you choose replaces it by the App Store's rules.")
                        .font(Fonts.line)
                        .foregroundStyle(.secondary)
                }
            }
            offers
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { model.load() }
    }

    @ViewBuilder private var offers: some View {
        if let failure = model.failure {
            Text(String(format: String(localized: "Buying in the App Store is not available right now: %@"), failure))
                .font(.footnote)
                .foregroundStyle(.secondary)
            message
            restoreButton
            #if !os(tvOS)
                .font(.footnote)
            #endif
                .frame(maxWidth: .infinity)
        } else if let plans = model.plans {
            // VPN4TV: each row buys at one tap: the App Store shows its own
            // sheet with the price and asks before anything is paid.
            ForEach(plans) { plan in
                Button {
                    model.buy(plan)
                } label: {
                    row(plan)
                }
                #if !os(tvOS)
                .buttonStyle(TermButtonStyle(isTight: isTight))
                #endif
                .disabled(model.busy)
                .accessibilityIdentifier("vpn4tv.plan.\(plan.term?.rawValue ?? "")")
            }
            message
            finePrint
        } else {
            // As tall as the terms that take its place: the buttons under it
            // do not move from under a finger when the prices come.
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: Self.offersHeight(isTight: isTight))
        }
    }

    /// Four rows, the lines and the links under them, in the usual text size.
    private static func offersHeight(isTight: Bool) -> CGFloat {
        #if os(tvOS)
            560
        #else
            isTight ? 300 : 334
        #endif
    }

    /// VPN4TV: the full price is the largest thing in the row (App Review
    /// 3.1.2(c)), what a month of it comes to is small and under it.
    private func row(_ plan: StoreBilling.Plan) -> some View {
        let big = dynamicTypeSize.isAccessibilitySize
        return Group {
            if big {
                VStack(alignment: .leading, spacing: 4) {
                    names(plan)
                    prices(plan, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 10) {
                    names(plan)
                    Spacer(minLength: 0)
                    prices(plan, alignment: .trailing)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func names(_ plan: StoreBilling.Plan) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: Self.termName(plan.term))
                .font(Fonts.term)
            Text(verbatim: Self.details(plan))
                .font(Fonts.details)
                .foregroundStyle(.secondary)
        }
        #if !os(tvOS)
        .foregroundStyle(Color.primary)
        #endif
        .multilineTextAlignment(.leading)
    }

    private func prices(_ plan: StoreBilling.Plan, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 1) {
            Text(verbatim: plan.price)
                .font(Fonts.price)
            #if !os(tvOS)
                .foregroundStyle(.tint)
            #endif
            if let monthly = plan.monthly {
                Text("\(monthly) a month")
                    .font(Fonts.fine)
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: true)
    }

    @ViewBuilder private var message: some View {
        if let message = model.message {
            Text(verbatim: message)
                .font(.footnote)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
    }

    /// VPN4TV: that money is taken after the free days, in words (HIG: «make
    /// sure people know that when the free trial is over, a payment will be
    /// automatically initiated»), the restore and the links.
    private var finePrint: some View {
        VStack(spacing: isTight ? 5 : 7) {
            Group {
                if model.hasTrial {
                    Text("After the free days the price shown is charged. The subscription renews by itself until you cancel it in your Apple account's subscriptions.")
                } else {
                    Text("The subscription renews by itself at the price shown until you cancel it in your Apple account's subscriptions. A free trial is given once per Apple account.")
                }
            }
            .font(Fonts.fine)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            #if os(tvOS)
                restoreButton
                legalAddresses
            #else
                links
            #endif
        }
        .frame(maxWidth: .infinity)
    }

    private var restoreButton: some View {
        Button {
            model.restore()
        } label: {
            Text("Restore Purchases")
            #if !os(tvOS)
                .vpn4tvFinger()
            #endif
        }
        #if !os(tvOS)
        .buttonStyle(.borderless)
        #endif
        .disabled(model.busy)
        .accessibilityIdentifier("vpn4tv.restore")
    }

    #if os(tvOS)
        /// tvOS has no browser: the addresses, as the data notice gives its own.
        private var legalAddresses: some View {
            VStack(spacing: 2) {
                Text("Terms of Use: apple.com/legal/internet-services/itunes/dev/stdeula")
                Text("Privacy Policy: vpn4tv.com/privacy.html")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }
    #else
        /// One line on a phone: the short names, the full ones for VoiceOver.
        private var links: some View {
            Group {
                if #available(iOS 16.0, macOS 13.0, *) {
                    ViewThatFits(in: .horizontal) {
                        linksInOneLine
                        linksInTwoLines
                            .fixedSize(horizontal: true, vertical: false)
                        linksInColumn
                    }
                } else {
                    // VPN4TV: a view of its own, not its parts written here:
                    // the Mac is always past this check, and in a branch that
                    // never runs the 27 SDK's ViewBuilder joins several views
                    // into TupleContent, which older systems do not have: the
                    // page ended the app there.
                    linksInTwoLines
                }
            }
            .font(isTight ? .caption : .footnote)
        }

        private var linksInOneLine: some View {
            HStack(spacing: 12) {
                restoreButton
                termsLink
                privacyLink
            }
            .fixedSize(horizontal: true, vertical: false)
        }

        private var linksInTwoLines: some View {
            VStack(spacing: 6) {
                restoreButton
                HStack(spacing: 18) {
                    termsLink
                    privacyLink
                }
            }
        }

        /// The largest text, where a word would be broken beside another.
        private var linksInColumn: some View {
            VStack(spacing: 10) {
                restoreButton
                termsLink
                privacyLink
            }
            .multilineTextAlignment(.center)
        }

        private var termsLink: some View {
            Link(destination: Self.termsOfUse) { Text("Terms").vpn4tvFinger() }
                .accessibilityLabel(Text("Terms of Use"))
        }

        private var privacyLink: some View {
            Link(destination: VPN4TVDataNoticeView.privacyPolicy) { Text("Privacy").vpn4tvFinger() }
                .accessibilityLabel(Text("Privacy Policy"))
        }
    #endif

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
        // In a narrow row the line breaks between the two, not after a number.
        let devices = String(localized: "\(plan.devices) devices").replacingOccurrences(of: " ", with: "\u{00A0}")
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

#if !os(tvOS)
    private extension View {
        /// VPN4TV: a small line of text takes a tap from above and below it,
        /// without standing further from its neighbours.
        func vpn4tvFinger() -> some View {
            padding(.vertical, 10)
                .contentShape(Rectangle())
                .padding(.vertical, -10)
        }
    }

    /// VPN4TV: a row that buys at one tap, looking like a row of the system's
    /// grouped lists with its price in the colour of what can be pressed.
    private struct TermButtonStyle: ButtonStyle {
        let isTight: Bool

        func makeBody(configuration: Configuration) -> some View {
            Row(configuration: configuration, isTight: isTight)
        }

        private struct Row: View {
            let configuration: Configuration
            let isTight: Bool
            @Environment(\.isEnabled) private var isEnabled

            var body: some View {
                let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                configuration.label
                    .padding(.horizontal, 14)
                    .padding(.vertical, isTight ? 4 : 7)
                    .frame(maxWidth: .infinity, minHeight: isTight ? 52 : 56)
                    .vpn4tvCard()
                    .overlay(shape.fill(Color.primary.opacity(configuration.isPressed ? 0.1 : 0)))
                    .contentShape(shape)
                    .opacity(isEnabled ? 1 : 0.5)
                #if os(iOS)
                    .contentShape(.hoverEffect, shape)
                    .hoverEffect(.highlight)
                #endif
            }
        }
    }
#endif
