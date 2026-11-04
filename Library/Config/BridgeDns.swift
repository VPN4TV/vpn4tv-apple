import Foundation

/// DNS servers for the Outline and AmneziaWG bridges to resolve their own
/// servers with: the core asks them itself, outside the tunnel: the "dns" field
/// of the bridge config, a list of IP addresses with an optional port (libbox
/// bridge_dns.go). Port of BridgeDns.kt (Android 5.4.2).
///
/// Without it a bridge given its server by name asked the system resolver, i.e.
/// the DNS of the VPN network, our own tun: in a profile made only of bridges the
/// query went hijack-dns → dns-remote → select → the very bridge that needed the
/// answer, a loop.
///
/// Applied when a bridge starts, in memory, like BridgeAuth: the sidecars stay as
/// they are, so every saved profile gets it. A core without the field ignores it;
/// the core keeps its system resolver when none is given.
enum BridgeDns {
    /// outline / wireproxy sidecar: the servers for every endpoint, unless the sidecar names its own.
    static func applyToEndpoints(_ json: String, servers: [String] = DnsProviders.bridgeDnsServers) -> String {
        guard !servers.isEmpty, var root = JSON.object(json), root["dns"] == nil else { return json }
        root["dns"] = servers
        return BridgeAuth.serialize(root) ?? json
    }
}
