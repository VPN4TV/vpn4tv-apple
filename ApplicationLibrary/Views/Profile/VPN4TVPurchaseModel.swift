import Combine
import Library
import SwiftUI

/// VPN4TV: the purchase part of the add-key screen, apart from its views: the
/// page lays itself out anew when a phone is turned, an iPhone Duo is opened
/// or a window grows, and a purchase under way, its message and the prices
/// must come through that.
@MainActor
public final class VPN4TVPurchaseModel: ObservableObject {
    /// The terms on sale, the year first: few take it, and it brings half of
    /// the money (the bot's first purchases, autumn 2026).
    @Published private(set) var plans: [StoreBilling.Plan]?
    /// Why nothing is on sale.
    @Published private(set) var failure: String?
    /// What became of the purchase, or of «Restore Purchases».
    @Published private(set) var message: String?
    @Published private(set) var busy = false
    @Published private(set) var subscribed = false
    /// The subscription's key is in the app: the screen has done its work.
    @Published private(set) var keyAdded = false

    private let billing = StoreBilling.shared
    private var events: AnyCancellable?
    private var loading: Task<Void, Never>?

    public init() {
        events = billing.events.sink { [weak self] event in
            self?.handle(event)
        }
    }

    /// Any of the terms comes with free days for this Apple account.
    var hasTrial: Bool {
        plans?.contains { $0.trialDays > 0 } ?? false
    }

    /// Once per screen, whichever way it is laid out; again when nothing came
    /// (no network then).
    func load() {
        guard loading == nil, plans == nil else { return }
        loading = Task {
            await billing.refreshCountry()
            switch await billing.plans() {
            case let .success(list):
                plans = list.reversed()
                failure = nil
            case let .failure(error):
                failure = error.localizedDescription
            }
            subscribed = await billing.isSubscribed()
            // A purchase made earlier on this Apple account (another device, a
            // reinstall) comes back by itself.
            await billing.restore(force: true, announce: true)
            loading = nil
        }
    }

    func buy(_ plan: StoreBilling.Plan) {
        guard !busy else { return }
        busy = true
        message = nil
        Task { await billing.buy(plan) }
    }

    func restore() {
        guard !busy else { return }
        busy = true
        message = nil
        Task {
            let found = await billing.restoreByHand()
            busy = false
            switch found {
            case .added: keyAdded = true
            case .alreadyThere: tell(String(localized: "The key of your subscription is already in the app."))
            case .nothing: tell(String(localized: "No purchases found on this Apple account."))
            case .notChecked: tell(String(localized: "Couldn't check your purchases. Try again later."))
            case let .failed(why): tell(why)
            }
        }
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
        case .keyAdded:
            keyAdded = true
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
}
