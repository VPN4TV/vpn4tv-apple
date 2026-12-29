import Foundation

// VPN4TV: the key bought as an App Store subscription, the part that needs no
// StoreKit: which products are on sale, which countries buy in the App Store
// and how the bot is told that the app comes from there. As Android's
// PlayBilling (owner, 2026-12-13, through the head: «Делаем аналогично Гуглу»
// and «Витрина покупок в эпле показывается везде кроме рф»).
//
// The App Store has no base plans: a term is a product of its own. One
// subscription group holds the four, so a person has one of them at a time and
// a change of term replaces the subscription (an upgrade at once, a downgrade
// from the next renewal: App Store rules for a group's levels).
public enum StorePlans {
    /// A term on sale. The raw value is the end of the product's identifier,
    /// the same word as the Play base plan, so the head reads both alike.
    public enum Term: String, CaseIterable, Sendable {
        case week = "p1w"
        case month = "p1m"
        case halfYear = "p6m"
        case year = "p1y"

        /// Devices the key allows: as Tribute's and Play's, 6 for half a year
        /// and a year, 3 for a week and a month.
        public var devices: Int {
            switch self {
            case .week, .month: 3
            case .halfYear, .year: 6
            }
        }

        public var productID: String { StorePlans.productPrefix + rawValue }
    }

    static let productPrefix = "vpn4tv_premium_"

    /// The identifiers asked of the App Store, week to year.
    public static let productIDs: [String] = Term.allCases.map(\.productID)

    public static func term(of productID: String) -> Term? {
        guard productID.hasPrefix(productPrefix) else { return nil }
        return Term(rawValue: String(productID.dropFirst(productPrefix.count)))
    }

    /// Where a product stands on the screen: week to year, unknown ones last.
    public static func order(of productID: String) -> Int {
        term(of: productID).flatMap { Term.allCases.firstIndex(of: $0) } ?? Int.max
    }

    /// The storefronts that keep the bot, by the three-letter code StoreKit
    /// gives (Storefront.countryCode): Russia only. India buys in the app
    /// here, unlike Play, where it was approved with the bot.
    static let botCountries: Set<String> = ["RUS"]

    /// Whether this App Store country buys the key in the app. An empty code
    /// (the App Store has not answered, or there is no account) keeps the bot,
    /// as before.
    public static func buysInStore(_ country: String) -> Bool {
        !country.isEmpty && !botCountries.contains(country.uppercased())
    }

    /// What the bot is started with. Where the key is bought in the app the
    /// screen's id carries the mark as_, and the bot answers by its App Store
    /// rules (the head's side; Android's mark is gp_).
    /// The app's version stands behind the id: the phone brings it to the
    /// bot, so support knows it also where this device never gets through to
    /// our server (Android 5.9.0, which adds Android's level).
    public static func botStart(uuid: String, inStore: Bool, version: String = Bundle.main.version) -> String {
        (inStore ? "as_\(uuid)" : uuid) + appMark(version)
    }

    /// "_v5-9-0". The bot knows the id only if what follows it is exactly this
    /// (parseStart of the head), so a version of another form is left out.
    static func appMark(_ version: String) -> String {
        guard let numbers = version.range(of: #"^[0-9]{1,2}\.[0-9]{1,2}\.[0-9]{1,3}(?![0-9])"#, options: .regularExpression) else { return "" }
        return "_v" + version[numbers].replacingOccurrences(of: ".", with: "-")
    }

    /// The same for the polls: the server learns that the ten digits typed by
    /// hand come from an App Store device (Android: &src=gp).
    public static func pollSource(inStore: Bool) -> String {
        inStore ? "&src=as" : ""
    }

    /// A period's unit, as StoreKit names them, without importing it.
    public enum Unit: Sendable {
        case day, week, month, year
    }

    /// Days of a free trial's period: 3 days and 1 week are what a trial is
    /// here; months and years are counted roughly, for the text only.
    public static func days(_ value: Int, _ unit: Unit) -> Int {
        switch unit {
        case .day: value
        case .week: value * 7
        case .month: value * 30
        case .year: value * 365
        }
    }
}
