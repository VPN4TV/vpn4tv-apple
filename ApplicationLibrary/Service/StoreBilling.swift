import Combine
import Foundation
import Library
import StoreKit

// VPN4TV: the key bought as an App Store subscription (owner, 2026-12-13: all
// the preparation that can be done while the organization account is being
// approved, «в том числе по биллингу и внутренним покупкам»; through the head
// the same day: «Делаем аналогично Гуглу»). After Android's PlayBilling.
//
// Who buys here: every App Store country alike (owner, 2026-12-31; Russia kept
// the bot before). An app that sells its key past the App Store in one country
// is against App Review 3.1.1, and hiding it from the reviewers against 2.3.1.
//
// Four subscriptions of one group, a term each (StorePlans.Term), with a
// 3-day free trial as the group's introductory offer, which the App Store
// gives once per Apple account. A purchase goes to the head as StoreKit signed
// it (StoreKeys); the head checks it, issues or extends the key and answers
// with the key's link, which is added as a usual key. A transaction is
// finished only after the head's last word on it: one left unfinished comes
// again at the next launch.
@MainActor
public final class StoreBilling: ObservableObject {
    public static let shared = StoreBilling()

    /// One term on sale.
    public struct Plan: Identifiable {
        /// The product's identifier.
        public let id: String
        public let term: StorePlans.Term?
        /// The price of each renewal, as the App Store formats it in the
        /// buyer's currency.
        public let price: String
        /// What a month of a longer term comes to, beside its full price
        /// (HIG, in-app purchase); nil for a week and a month.
        public let monthly: String?
        /// Free days before the first payment; 0 when this Apple account gets
        /// no trial.
        public let trialDays: Int
        public let devices: Int
        /// Nil only for the made-up terms of a debug build (samplePlans).
        let product: Product?
    }

    /// What became of a purchase, for the screen that started it.
    public enum Event {
        /// Paid: the purchase is with the head and the key is being added.
        case processing
        case keyAdded(String)
        /// Waits for an approval (Ask to Buy, the bank): the key comes later
        /// by itself.
        case pending
        case cancelled
        case failed(String)
    }

    public let events = PassthroughSubject<Event, Never>()

    /// The App Store country, for the report to support: the one kept from
    /// the last time at once, then StoreKit's answer ("" if it never
    /// answered).
    @Published public private(set) var country: String

    /// Whether this device buys the key in the app; where it does, nothing in
    /// the app says «add a key through Telegram» (as on Android).
    public var buysInStore: Bool {
        Self.isAvailable
    }

    /// The App Store sells nothing to a build that did not come from it: the
    /// Mac build with a system extension, sold outside the store, keeps the
    /// bot.
    private static var isAvailable: Bool {
        !Variant.useSystemExtension
    }

    private weak var environments: ExtensionEnvironments?
    /// The way to the head; a test puts its own head here.
    var post: StoreKeys.Post = StoreKeys.post
    private var updatesTask: Task<Void, Never>?
    private var storefrontTask: Task<Void, Never>?
    private var retrying: Set<UInt64> = []

    private init() {
        country = SharedPreferences.storeCountry.getBlocking()
    }

    // MARK: - launch

    /// Once per launch, from the home screen: the App Store's own news of this
    /// account (a renewal, a purchase approved later or made on another
    /// device, a refund) go to the head while the app runs, and the account's
    /// subscriptions are sent to it again, at most every 6 hours.
    public func start(environments: ExtensionEnvironments) {
        self.environments = environments
        guard Self.isAvailable, updatesTask == nil else { return }
        updatesTask = Task { [weak self] in
            for await result in Transaction.updates {
                await self?.take(result, from: .update)
            }
        }
        storefrontTask = Task { [weak self] in
            for await storefront in Storefront.updates {
                await self?.remember(country: storefront.countryCode)
            }
        }
        Task { await restore() }
    }

    /// The App Store country, asked anew; the one kept before when StoreKit
    /// does not answer.
    @discardableResult
    public func refreshCountry() async -> String {
        guard Self.isAvailable else { return country }
        if let code = await Storefront.current?.countryCode {
            await remember(country: code)
        }
        return country
    }

    private func remember(country code: String) async {
        let code = code.uppercased()
        guard !code.isEmpty, code != country else { return }
        country = code
        await SharedPreferences.storeCountry.set(code)
    }

    // MARK: - what is on sale

    /// The terms on sale in the buyer's currency, week to year; a failure says
    /// why in words.
    public func plans() async -> Result<[Plan], Error> {
        #if DEBUG
            if let plans = Self.samplePlans { return .success(plans) }
        #endif
        do {
            let products = try await Product.products(for: StorePlans.productIDs)
                .filter { $0.subscription != nil }
                .sorted { StorePlans.order(of: $0.id) < StorePlans.order(of: $1.id) }
            guard !products.isEmpty else { throw Failure.notOnSale }
            // The trial belongs to the group: an account that used it once
            // gets none on any term.
            let eligible = await products[0].subscription?.isEligibleForIntroOffer ?? false
            return .success(products.map { product in
                let term = StorePlans.term(of: product.id)
                var trial = 0
                if eligible, let offer = product.subscription?.introductoryOffer, offer.paymentMode == .freeTrial {
                    trial = StorePlans.days(offer.period.value * offer.periodCount, Self.unit(offer.period.unit))
                }
                let months = term?.months ?? 0
                let monthly = months > 1 ? (product.price / Decimal(months)).formatted(product.priceFormatStyle) : nil
                return Plan(id: product.id, term: term, price: product.displayPrice, monthly: monthly, trialDays: trial,
                            devices: term?.devices ?? 0, product: product)
            })
        } catch {
            return .failure(error)
        }
    }

    #if DEBUG
        /// A simulator has no App Store, nor has a debug build on the Mac: the
        /// walks through the interface and the pictures of the add-key page
        /// (SFIUITests) ask for terms at made-up prices by a launch argument.
        /// Nothing can be bought by them.
        private static var samplePlans: [Plan]? {
            guard UserDefaults.standard.bool(forKey: "vpn4tv.sample_plans") || Variant.screenshotMode else { return nil }
            let prices: [StorePlans.Term: Decimal] = [.week: 1.99, .month: 4.99, .halfYear: 25.99, .year: 43.99]
            return StorePlans.Term.allCases.map { term in
                let price = prices[term] ?? 0
                let style = Decimal.FormatStyle.Currency(code: "USD")
                return Plan(id: term.rawValue, term: term, price: price.formatted(style),
                            monthly: term.months > 1 ? (price / Decimal(term.months)).formatted(style) : nil,
                            trialDays: 3, devices: term.devices, product: nil)
            }
        }
    #endif

    private static func unit(_ unit: Product.SubscriptionPeriod.Unit) -> StorePlans.Unit {
        switch unit {
        case .day: .day
        case .week: .week
        case .month: .month
        case .year: .year
        @unknown default: .day
        }
    }

    public enum Failure: LocalizedError {
        case notOnSale

        public var errorDescription: String? {
            switch self {
            case .notOnSale: String(localized: "The App Store returned no subscriptions. Try again later")
            }
        }
    }

    /// Whether this Apple account has one of our subscriptions in force: a
    /// term chosen then replaces it, which the screen says before the App
    /// Store's sheet opens.
    public func isSubscribed() async -> Bool {
        for await result in Transaction.currentEntitlements {
            if StorePlans.term(of: result.unsafePayloadValue.productID) != nil { return true }
        }
        return false
    }

    // MARK: - buying

    /// Opens the App Store's purchase sheet; the outcome comes as an Event. A
    /// subscription this account already has is replaced by the App Store
    /// itself: all four are one group.
    public func buy(_ plan: Plan) async {
        guard let product = plan.product else { return events.send(.cancelled) }
        do {
            let token = await StoreKeys.accountToken()
            switch try await product.purchase(options: [.appAccountToken(token)]) {
            case let .success(result):
                events.send(.processing)
                await take(result, from: .purchase)
            case .userCancelled:
                events.send(.cancelled)
            case .pending:
                events.send(.pending)
            @unknown default:
                events.send(.cancelled)
            }
        } catch {
            events.send(.failed(error.localizedDescription))
        }
    }

    private enum Source {
        /// Bought on the screen just now: the screen is told whatever comes.
        case purchase
        /// The App Store's own news while the app runs: only a new key is told.
        case update
    }

    /// A transaction to the head, then its key into the app.
    private func take(_ result: VerificationResult<Transaction>, from source: Source) async {
        let transaction = result.unsafePayloadValue
        guard StorePlans.term(of: transaction.productID) != nil else { return }
        let outcome = await redeem(result)
        switch outcome {
        case let .key(key):
            await transaction.finish()
            do {
                let added = try await addKey(key)
                if source == .purchase || !added.wasKnown { events.send(.keyAdded(added.name)) }
            } catch {
                if source == .purchase { events.send(.failed(error.localizedDescription)) }
            }
        case .pending:
            if source == .purchase { events.send(.pending) }
            retryLater(result)
        case let .gone(reason, _), let .refused(reason):
            await transaction.finish()
            if source == .purchase { events.send(.failed(reason)) }
        case .retryLater:
            if source == .purchase {
                events.send(.failed(String(localized: "Paid, but our server has not answered yet. The key will be added by itself in a few minutes.")))
            }
            retryLater(result)
        }
    }

    private func redeem(_ result: VerificationResult<Transaction>) async -> StoreKeys.Outcome {
        let transaction = result.unsafePayloadValue
        let token = await StoreKeys.accountToken()
        let outcome = await StoreKeys.redeem(
            signedTransaction: result.jwsRepresentation,
            productID: transaction.productID,
            accountToken: token.uuidString,
            bundleID: Bundle.main.bundleIdentifier ?? "",
            post: post
        )
        if case let .key(key) = outcome {
            await StoreKeys.remember(key, productID: transaction.productID)
        }
        return outcome
    }

    /// A purchase the head has not taken yet (it could not be reached, or the
    /// payment is still being processed): asked again after 30 s, 2 and 10
    /// minutes while the app runs, then at the next launch.
    private func retryLater(_ result: VerificationResult<Transaction>) {
        let id = result.unsafePayloadValue.id
        guard retrying.insert(id).inserted else { return }
        Task { [weak self] in
            for wait: UInt64 in [30, 120, 600] {
                try? await Task.sleep(nanoseconds: wait * NSEC_PER_SEC)
                guard let self else { return }
                let outcome = await self.redeem(result)
                guard outcome.isFinal else { continue }
                await result.unsafePayloadValue.finish()
                if case let .key(key) = outcome, let added = try? await self.addKey(key), !added.wasKnown {
                    self.events.send(.keyAdded(added.name))
                }
                break
            }
            self?.retrying.remove(id)
        }
    }

    // MARK: - restore

    /// The subscriptions of this Apple account to the head again (at launch,
    /// at most every 6 hours unless `force`): a new device or a reinstall gets
    /// its key back, a renewed one its new term. The key of the latest term is
    /// added if the app does not have it; `announce` tells the screen, and only
    /// of a key that was not in the app yet: the add-key screen closes on
    /// keyAdded, and with the subscription's key already there it would close
    /// at once, leaving no way to change the term.
    public func restore(force: Bool = false, announce: Bool = false) async {
        guard Self.isAvailable else { return }
        let last = await SharedPreferences.storeRestoredAt.get()
        guard restoring == nil, force || Date().timeIntervalSince1970 - last >= 6 * 3600 else { return }
        let found = await restoreOnce()
        guard announce else { return }
        switch found {
        case let .added(name): events.send(.keyAdded(name))
        case let .failed(why): events.send(.failed(why))
        case .alreadyThere, .nothing, .notChecked: break
        }
    }

    /// What «Restore Purchases» found.
    public enum Restored {
        case added(String)
        /// The subscription's key is in the app already.
        case alreadyThere
        case nothing
        /// The App Store has a purchase, but the head gave no answer on it.
        case notChecked
        case failed(String)
    }

    /// «Restore Purchases»: the App Store is asked for this account's
    /// purchases anew (it may ask to sign in), then they go to the head. The
    /// button always gets an answer: a restore the screen began by itself ends
    /// first, and this one asks after it.
    public func restoreByHand() async -> Restored {
        try? await AppStore.sync()
        while let running = restoring { _ = await running.value }
        return await restoreOnce()
    }

    /// The restore under way; it takes itself off before it ends, so whoever
    /// waited for it finds the place free.
    private var restoring: Task<Restored, Never>?

    private func restoreOnce() async -> Restored {
        let task = Task { () -> Restored in
            defer { restoring = nil }
            return await findPurchases()
        }
        restoring = task
        return await task.value
    }

    private func findPurchases() async -> Restored {
        await refreshCountry()
        var keys: [StoreKeys.Key] = []
        var allAnswered = true
        for await result in Transaction.currentEntitlements {
            let transaction = result.unsafePayloadValue
            guard StorePlans.term(of: transaction.productID) != nil else { continue }
            let outcome = await redeem(result)
            if case let .key(key) = outcome { keys.append(key) }
            if outcome.isFinal {
                await transaction.finish()
            } else {
                allAnswered = false
            }
        }
        // A head that did not answer is asked again at the next launch.
        if allAnswered { await SharedPreferences.storeRestoredAt.set(Date().timeIntervalSince1970) }
        guard let latest = StoreKeys.latest(keys) else { return allAnswered ? .nothing : .notChecked }
        do {
            let added = try await addKey(latest)
            return added.wasKnown ? .alreadyThere : .added(added.name)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    // MARK: - the key into the app

    /// The key into the app, once: a key whose link the app already has is not
    /// added again (a restore at each launch sends the same purchases). One at
    /// a time: a purchase and a restore that bring the same key together must
    /// not both find it missing.
    private func addKey(_ key: StoreKeys.Key) async throws -> (name: String, wasKnown: Bool) {
        let previous = adding
        let task = Task { () -> Result<(name: String, wasKnown: Bool), Error> in
            await previous?.value
            do {
                return .success(try await self.addKeyNow(key))
            } catch {
                return .failure(error)
            }
        }
        adding = Task { _ = await task.value }
        return try await task.value.get()
    }

    private var adding: Task<Void, Never>?

    private func addKeyNow(_ key: StoreKeys.Key) async throws -> (name: String, wasKnown: Bool) {
        if let existing = try await ProfileManager.list().first(where: { $0.remoteURL == key.url }) {
            return (existing.name, true)
        }
        let name = try await ManualImporter.importText(key.url)
        if let environments {
            environments.profileUpdate.send()
            environments.selectedProfileUpdate.send()
            // The new key is the selected one: a running tunnel switches to
            // it, a stopped one starts with it next time.
            try? await environments.applySelectedProfile()
        }
        await ProfileUpdateTask.scheduleAfterImport()
        return (name, false)
    }
}
