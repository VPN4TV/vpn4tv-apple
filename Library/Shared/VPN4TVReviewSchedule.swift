import Foundation

/// VPN4TV: when the iPhone and the iPad may ask StoreKit for the rating
/// request (ApplicationLibrary's VPN4TVReviewRequest asks it): only after the
/// VPN has been of use, never from a button (HIG, ratings and reviews: after
/// people have shown engagement, without pestering them). A Connect on Home
/// that brought the tunnel up counts; the request may come after such a
/// connect from the fifth one on, on the third different day at the
/// earliest, at most once per version of the app and two weeks after the
/// previous request at the soonest. In the app's own defaults: a reinstall
/// starts over.
public struct VPN4TVReviewSchedule {
    public static let connectsNeeded = 5
    public static let daysNeeded = 3
    public static let spacing: TimeInterval = 14 * 86400

    private enum Keys {
        static let connects = "vpn4tv.review.connects"
        static let days = "vpn4tv.review.days"
        static let lastRequest = "vpn4tv.review.lastRequest"
        static let lastVersion = "vpn4tv.review.lastVersion"
    }

    private let defaults: UserDefaults
    private let calendar: Calendar

    public init(defaults: UserDefaults = .standard, calendar: Calendar = .current) {
        self.defaults = defaults
        self.calendar = calendar
    }

    /// A Connect on Home brought the tunnel up: one more connect, and its day
    /// when it is a new one. Counted only as far as the thresholds.
    public func recordConnect(at now: Date = Date()) {
        let connects = defaults.integer(forKey: Keys.connects)
        if connects < Self.connectsNeeded {
            defaults.set(connects + 1, forKey: Keys.connects)
        }
        var days = defaults.stringArray(forKey: Keys.days) ?? []
        let today = dayStamp(now)
        if days.count < Self.daysNeeded, !days.contains(today) {
            days.append(today)
            defaults.set(days, forKey: Keys.days)
        }
    }

    /// Whether the request may come now, in this version of the app.
    public func isDue(at now: Date = Date(), version: String) -> Bool {
        guard defaults.integer(forKey: Keys.connects) >= Self.connectsNeeded,
              (defaults.stringArray(forKey: Keys.days) ?? []).count >= Self.daysNeeded,
              defaults.string(forKey: Keys.lastVersion) != version
        else {
            return false
        }
        if let last = defaults.object(forKey: Keys.lastRequest) as? Date, now.timeIntervalSince(last) < Self.spacing {
            return false
        }
        return true
    }

    /// The request was made: not again in this version, nor within two
    /// weeks. Whether the system showed it, the app cannot know.
    public func recordRequest(at now: Date = Date(), version: String) {
        defaults.set(now, forKey: Keys.lastRequest)
        defaults.set(version, forKey: Keys.lastVersion)
    }

    private func dayStamp(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
