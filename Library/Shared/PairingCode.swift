import Foundation

/// VPN4TV: the two ids of the add-key screen: the one in the QR and in the
/// links to the bot, and the ten digits. They stay the same until they have
/// not been on the screen for half an hour: the server keeps what the bot sent
/// for an id until it is picked up, so a key that came after the screen had
/// been closed, or after the system had ended the app while the user was in
/// Telegram, is there when the screen is opened again. A key that was added
/// ends them. As Android's PairingCode; in the app's own defaults.
public struct PairingCode: Equatable {
    public let uuid: String
    public let digits: String

    public static let kept: TimeInterval = 30 * 60

    private enum Keys {
        static let uuid = "vpn4tv.pairing.uuid"
        static let digits = "vpn4tv.pairing.digits"
        static let seen = "vpn4tv.pairing.seen"
    }

    public static func current(in defaults: UserDefaults = .standard, at now: Date = Date()) -> PairingCode {
        // A time ahead of now was written with a wrong clock: how old the ids
        // are is not known.
        if let uuid = defaults.string(forKey: Keys.uuid),
           let digits = defaults.string(forKey: Keys.digits),
           let seen = defaults.object(forKey: Keys.seen) as? Date,
           (0 ..< kept).contains(now.timeIntervalSince(seen))
        {
            return PairingCode(uuid: uuid, digits: digits)
        }
        let fresh = PairingCode(
            uuid: UUID().uuidString,
            digits: (0 ..< 10).map { _ in String(Int.random(in: 0 ... 9)) }.joined()
        )
        defaults.set(fresh.uuid, forKey: Keys.uuid)
        defaults.set(fresh.digits, forKey: Keys.digits)
        defaults.set(now, forKey: Keys.seen)
        return fresh
    }

    /// On the screen at this moment: the half hour starts anew. Not after the
    /// ids have ended, and not when others have taken their place.
    public func seen(in defaults: UserDefaults = .standard, at now: Date = Date()) {
        guard defaults.string(forKey: Keys.uuid) == uuid else { return }
        defaults.set(now, forKey: Keys.seen)
    }

    /// A key was added: the server gives the same one again for three minutes,
    /// the next screen is for another.
    public static func used(in defaults: UserDefaults = .standard) {
        for key in [Keys.uuid, Keys.digits, Keys.seen] {
            defaults.removeObject(forKey: key)
        }
    }
}
