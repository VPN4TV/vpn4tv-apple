import Combine
import Foundation

/// VPN4TV: the keys that come into the app, by whatever way: the bot, a
/// purchase or one restored at launch, a link opened with the app, a key
/// shared, pasted or dropped, the TV's page on the local network, the TV's
/// backup. The add-key screen closes when one came while it stood open, and
/// does not open by itself over one on its way: with a key there it would offer
/// to buy what the person has (as on Android: MainActivity.profileImported).
@MainActor
public final class KeyArrivals: ObservableObject {
    public static let shared = KeyArrivals()

    /// The keys that came since the app started; the same key again counts too.
    @Published public private(set) var count = 0
    /// The keys on their way from outside the add-key screen: a link opened
    /// with the app, keys shared from another one.
    @Published public private(set) var underWay = 0
    /// The app was opened with a link, or a key was shared with it, since it
    /// started, whether a key came of it or not: the add-key screen does not
    /// open by itself after that. Opening over the message why the key was not
    /// added, it took the message away.
    public private(set) var wasOffered = false

    private init() {}

    /// A key is in the app (ProfileManager.create, ManualImporter).
    public func came() {
        count += 1
    }

    /// A link was opened with the app: a key, a question or the reason why not
    /// follows.
    public func offered() {
        wasOffered = true
    }

    /// A key is on its way; `settled` follows, whether it came or not.
    public func expect() {
        offered()
        underWay += 1
    }

    public func settled() {
        underWay -= 1
    }
}
