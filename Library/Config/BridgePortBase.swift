import Foundation

/// VPN4TV: the loopback ports of the bridges, random per install, as Android's
/// xrayPortBase (Settings.kt: 20000–59000, kept once drawn). With the fixed
/// 42890 range every device listened on the same well-known ports.
///
/// ConfigGenerator and ConfigUpgrade keep the canonical range (BridgePorts.base
/// and its buckets), so the profiles and sidecars on disk stay as they are and
/// a bridge outbound is still recognised by the ports its sidecars serve. The
/// extension moves them to this install's base in memory when it starts the
/// bridges and the service, as BridgeAuth does with the password: a canonical
/// port p becomes p - BridgePorts.base + current, in the sidecars and in the
/// sing-box outbounds that reach them alike. Every saved profile gets it.
enum BridgePortBase {
    static let lowest = 20000
    static let highest = 59000
    private static let key = "bridge_port_base"

    /// The canonical span: the five buckets of 1000 from BridgePorts.base.
    static let span = BridgePorts.trusttunnelOffset + 1000

    /// This install's base, read once per process: the bridges outlive a
    /// reload (BridgeOrchestrator.sync), so their ports have to as well. Kept in
    /// the app group; if that is lost a new one is drawn, harmless since nothing
    /// on disk carries it.
    static let current: Int = {
        let store = UserDefaults(suiteName: FilePath.groupName)
        let saved = store?.integer(forKey: key) ?? 0
        if (lowest ... highest).contains(saved) { return saved }
        let base = Int.random(in: lowest ... highest)
        store?.set(base, forKey: key)
        return base
    }()

    /// A canonical port on this install; any other port as it is.
    static func map(_ port: Int) -> Int {
        guard port >= BridgePorts.base, port < BridgePorts.base + span else { return port }
        return port - BridgePorts.base + current
    }

    /// The ports the sidecars serve, as they come (canonical): the xray
    /// sidecar's inbounds, the endpoints of the others.
    static func servedPorts(_ sidecars: [String?]) -> Set<Int> {
        var ports = Set<Int>()
        for case let text? in sidecars {
            guard let root = JSON.object(text) else { continue }
            for key in ["inbounds", "endpoints"] {
                for entry in root[key] as? [[String: Any]] ?? [] {
                    if let port = entry["port"] as? Int, port > 0 { ports.insert(port) }
                }
            }
        }
        return ports
    }

    /// sing-box: the outbounds to our bridges on a port a sidecar serves.
    /// A foreign config, with no sidecars, comes back as it is.
    static func applyToSingbox(_ json: String, served: Set<Int>) -> String {
        guard !served.isEmpty, var root = JSON.object(json), var outbounds = root["outbounds"] as? [[String: Any]] else {
            return json
        }
        var changed = false
        for i in outbounds.indices where ConfigGenerator.isBridgeOutbound(outbounds[i]) {
            guard let port = outbounds[i]["server_port"] as? Int, served.contains(port), map(port) != port else { continue }
            outbounds[i]["server_port"] = map(port)
            changed = true
        }
        guard changed else { return json }
        root["outbounds"] = outbounds
        return BridgeAuth.serialize(root) ?? json
    }

    /// xray sidecar: its inbounds.
    static func applyToXray(_ json: String) -> String {
        apply(json, "inbounds")
    }

    /// outline / wireproxy / olcrtc / trusttunnel sidecars: their endpoints.
    static func applyToEndpoints(_ json: String) -> String {
        apply(json, "endpoints")
    }

    private static func apply(_ json: String, _ key: String) -> String {
        guard var root = JSON.object(json), var entries = root[key] as? [[String: Any]] else { return json }
        var changed = false
        for i in entries.indices {
            guard let port = entries[i]["port"] as? Int, map(port) != port else { continue }
            entries[i]["port"] = map(port)
            changed = true
        }
        guard changed else { return json }
        root[key] = entries
        return BridgeAuth.serialize(root) ?? json
    }
}
