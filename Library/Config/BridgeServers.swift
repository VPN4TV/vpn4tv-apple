import Foundation

/// VPN4TV: what a profile has besides the servers of its bridges that did not start.
///
/// A bridge none of whose servers can start ended the start of the VPN, though the key had servers of other kinds. Now
/// the VPN starts without that bridge: nobody listens on its ports, and the core takes its servers for dead. (One bad
/// server among good ones is left out inside the bridge.) Port of Android's BridgeServers.kt; the desktop has the same
/// rule in its core.
enum BridgeServers {
    /// The outbounds a person does not choose as a server.
    private static let notServers: Set<String> = ["", "direct", "block", "dns", "selector", "urltest"]

    /// True when `profile`, the core's config, has a server that goes through none of the bridges with the configs `failed`.
    static func othersLeft(profile: String, failed: [String]) -> Bool {
        let deadPorts = Set(failed.flatMap(ports))
        guard let root = JSON.object(profile) else { return false }
        return ((root.objArr("outbounds") ?? []) + (root.objArr("endpoints") ?? [])).contains { outbound in
            !notServers.contains(outbound.str("type"))
                && !(isLoopback(outbound.str("server")) && deadPorts.contains(outbound.int("server_port")))
        }
    }

    /// The xhttp bridge names its ports in inbounds, the others in endpoints.
    private static func ports(_ sidecar: String) -> [Int] {
        guard let root = JSON.object(sidecar) else { return [] }
        return ((root.objArr("inbounds") ?? []) + (root.objArr("endpoints") ?? [])).map { $0.int("port") }.filter { $0 > 0 }
    }

    private static func isLoopback(_ server: String) -> Bool { server.hasPrefix("127.") || server == "::1" }
}
