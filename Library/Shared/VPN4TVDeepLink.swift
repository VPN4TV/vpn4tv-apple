import Foundation

/// VPN4TV: the app's links to its own screens, vpn4tv://<screen>, which the
/// widgets open (WidgetExtension/WidgetTunnelControl.swift builds the same
/// ones) and the Home Screen quick actions share the handling of (SFI's
/// MainView). The scheme is the key links' too (vpn4tv://<base64>, as
/// ProxyParser.decodeVpn4tvLink reads them), so these are checked first; none
/// of the names decodes to a key. A link with a query is none of them: Apple
/// TV's Top Shelf card, vpn4tv://connect?server=…, is VPN4TVConnectLink.
public enum VPN4TVDeepLink: String, CaseIterable {
    /// Home.
    case home
    /// Home with the server list.
    case servers
    /// Home with Add Key (the bot's code, the other ways under it).
    case addKey = "add-key"
    /// The small widget's Connect before the VPN is allowed: Home with the
    /// VPN permission, as Home's own Connect asks for it, and the connection
    /// once it is given. Any app can open the link, so it never starts a VPN
    /// that is allowed already: then it is Home alone.
    case connect

    public static let scheme = "vpn4tv"

    public init?(_ url: URL) {
        guard url.scheme?.lowercased() == Self.scheme,
              let host = url.host?.lowercased(),
              url.path.isEmpty || url.path == "/",
              url.query == nil
        else {
            return nil
        }
        self.init(rawValue: host)
    }

    public var url: URL {
        URL(string: "\(Self.scheme)://\(rawValue)")!
    }
}
