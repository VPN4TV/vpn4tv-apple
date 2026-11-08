import Combine
import Foundation
import SwiftUI

/// VPN4TV: a sheet or an action of Home asked for from outside it: a Home
/// Screen quick action or a widget's link (SFI's MainView, after the data
/// notice), the log's Connect, a command of the iPad's menu bar
/// (VPN4TVCommands), or a card of Apple TV's Top Shelf (SFT's MainView). Home takes the request when it shows, also when the app
/// was launched by it (VPN4TVHomeView). On the iPhone and the iPad each window
/// has its own (MainView puts it in the environment: vpn4tvHomeRouter), so a
/// request goes to the Home of the window it came from; elsewhere the shared
/// one.
@MainActor
public final class VPN4TVHomeRouter: ObservableObject {
    public enum Request: Equatable {
        /// The server list; only while the VPN is connected, as Home's own
        /// server button (the list comes from the running core).
        case servers
        /// Add Key: the bot's code, the other ways under it.
        case addKey
        /// Connect, as Home's own button, while the VPN is off: Add Key
        /// when there is no key, the VPN permission when the VPN
        /// configuration does not exist yet (the icon's Connect, the log's,
        /// the menu bar's, and the small widget's before the VPN is allowed).
        case connect
        /// Disconnect, as Home's own button, while the VPN is on (the menu
        /// bar's).
        case disconnect
        /// The keys: their sheet, or the list under the key's name when the
        /// servers stand beside Home (the menu bar's Keys…).
        case keys
        /// Update key, as the button in Home's bar (the menu bar's).
        case updateKey
        /// The latency test of the server list, which opens for it unless it
        /// stands beside Home (the menu bar's).
        case testLatency
        /// A server of the selected key, from a card of Apple TV's Top Shelf
        /// (vpn4tv://connect?server=…, SFT's MainView): a VPN that is off
        /// connects as Connect does and switches to it once it is up; one
        /// that is on only switches. A name the key does not have does
        /// nothing.
        case connectServer(String)
    }

    public static let shared = VPN4TVHomeRouter()

    @Published public private(set) var request: Request?

    /// VPN4TV: what Home offers now, for the commands of the iPad's menu bar,
    /// which are dimmed when Home could not do them. Set by Home only.
    @Published public internal(set) var state = VPN4TVHomeState()

    public init() {}

    public func open(_ request: Request) {
        self.request = request
    }

    /// The request, once: Home presents it.
    func take() -> Request? {
        defer { request = nil }
        return request
    }
}

/// VPN4TV: Home's state as the menu bar needs it (VPN4TVHomeRouter.state).
public struct VPN4TVHomeState: Equatable {
    /// The selected key has a link to update from, and no update runs.
    public var canUpdateKey = false
    /// The server list stands beside Home: Servers… has nothing to open.
    public var serversBeside = false

    public init() {}
}

public extension EnvironmentValues {
    private struct VPN4TVHomeRouterKey: EnvironmentKey {
        static let defaultValue: VPN4TVHomeRouter? = nil
    }

    /// VPN4TV: the router of this window's Home (MainView's); nil: the
    /// shared one.
    var vpn4tvHomeRouter: VPN4TVHomeRouter? {
        get {
            self[VPN4TVHomeRouterKey.self]
        }
        set {
            self[VPN4TVHomeRouterKey.self] = newValue
        }
    }
}
