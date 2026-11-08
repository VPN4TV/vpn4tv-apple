import Foundation
import NetworkExtension
import TVServices

/// VPN4TV: the Top Shelf of Apple TV, shown when VPN4TV stands in the top row
/// of the Home Screen and has the focus: one row of square cards (HIG, Top
/// Shelf › sectioned content row; not the carousel, whose two buttons the
/// system titles Play and More Info), «Авто (лучший)», the server chosen
/// last, then the key's other servers, each with its country's flag. A card
/// opens the app with vpn4tv://connect?server=<name> (selected, or Play/Pause
/// on it): the app connects to that server, or switches to it when the VPN is
/// on (VPN4TVHomeView). The row's title says whether the VPN is on, through
/// which server. With no key, an expired key or fewer than four cards (a row
/// that would not fill the screen) there is no row: the system shows the
/// app's static Top Shelf image.
///
/// What the row holds the app keeps in the App Group (VPN4TVTopShelfSnapshot,
/// compiled in here too) and tells the system about when it changes
/// (VPN4TVTopShelf). The state is the system's own at the moment the row is
/// asked for: the app's record could be old (the tunnel may have stopped
/// while the app was closed), so when the system's cannot be read the title
/// says no state at all. Nothing comes from the network: the flags are in
/// this extension (Cards), without the VPN the server may be out of reach.
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent() async -> (any TVTopShelfContent)? {
        guard let snapshot = VPN4TVTopShelfSnapshot.load(), snapshot.showsCards() else {
            return nil
        }
        let cards = snapshot.cardTags.compactMap(Self.card)
        guard cards.count >= VPN4TVTopShelfSnapshot.minimumCards else {
            return nil
        }
        let status = await TunnelStatus.current()
        let row = TVTopShelfItemCollection<TVTopShelfSectionedItem>(items: cards)
        row.title = Self.title(snapshot, status: status)
        return TVTopShelfSectionedContent(sections: [row])
    }

    // MARK: - the row's title

    /// «Подключено: <server>» (as Home names it: «Авто — <its pick>» or the
    /// whole name with its tail), «Отключено — выберите сервер», the steps in
    /// between; «Подключиться» when the system's state cannot be read.
    private static func title(_ snapshot: VPN4TVTopShelfSnapshot, status: NEVPNStatus?) -> String {
        guard let status else {
            return String(localized: "Connect")
        }
        switch status {
        case .connected, .reasserting:
            let server = snapshot.serverLabel(auto: String(localized: "Auto (Best)")) { pick in
                String(format: String(localized: "Auto — %@"), pick)
            }
            guard let server else {
                return String(localized: "Connected")
            }
            return String(format: String(localized: "Connected: %@"), server)
        case .connecting:
            return String(localized: "Connecting…")
        case .disconnecting:
            return String(localized: "Disconnecting…")
        default:
            return String(localized: "Disconnected — Choose a Server")
        }
    }

    // MARK: - the cards

    /// A server's card: its name as the server list shows it (the system
    /// shows it under the focused card), a square picture, the app's link.
    private static func card(_ tag: String) -> TVTopShelfSectionedItem? {
        guard let link = VPN4TVConnectLink.url(server: tag) else {
            return nil
        }
        let item = TVTopShelfSectionedItem(identifier: "vpn4tv.server." + tag)
        item.title = tag == VPN4TVTopShelfSnapshot.autoTag ? String(localized: "Auto (Best)") : tag
        item.imageShape = .square
        let picture = pictureName(tag)
        item.setImageURL(Bundle.main.url(forResource: picture, withExtension: "png"), for: .screenScale1x)
        item.setImageURL(Bundle.main.url(forResource: picture + "@2x", withExtension: "png"), for: .screenScale2x)
        let action = TVTopShelfAction(url: link)
        item.playAction = action
        item.displayAction = action
        return item
    }

    /// The country's flag (Cards/flag-<code>), a bolt for «Авто (лучший)», a
    /// globe for a server whose name begins with no country this extension
    /// has a flag for (a key from elsewhere).
    private static func pictureName(_ tag: String) -> String {
        if tag == VPN4TVTopShelfSnapshot.autoTag {
            return "card-auto"
        }
        if var code = VPN4TVTopShelfSnapshot.countryCode(of: tag)?.lowercased() {
            // Britain's other code, as some keys name it.
            if code == "uk" {
                code = "gb"
            }
            let name = "flag-" + code
            if Bundle.main.url(forResource: name, withExtension: "png") != nil {
                return name
            }
        }
        return "card-globe"
    }
}

/// VPN4TV: the VPN configuration's status as the system has it, read the way
/// the iPhone's widgets read it (WidgetExtension/WidgetTunnelControl.swift).
private enum TunnelStatus {
    /// Longer, and the row comes without a state: the system wants it soon.
    private static let patience: TimeInterval = 1.5

    /// Nil when it cannot be read: an error, no configuration this extension
    /// can see (the TV has it once its VPN was allowed, which comes before
    /// any key), no answer in time.
    static func current() async -> NEVPNStatus? {
        await withCheckedContinuation { continuation in
            let answer = Answer(continuation)
            NETunnelProviderManager.loadAllFromPreferences { managers, _ in
                answer.give(managers?.first?.connection.status)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + patience) {
                answer.give(nil)
            }
        }
    }

    /// The first answer of the two, once.
    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<NEVPNStatus?, Never>?

        init(_ continuation: CheckedContinuation<NEVPNStatus?, Never>) {
            self.continuation = continuation
        }

        func give(_ status: NEVPNStatus?) {
            lock.lock()
            let waiting = continuation
            continuation = nil
            lock.unlock()
            waiting?.resume(returning: status)
        }
    }
}
