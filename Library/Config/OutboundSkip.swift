import Foundation
import Libbox

/// VPN4TV: a start without the one server the core could not set up; a Swift
/// port of bg/OutboundSkip from the Android client.
///
/// The core builds every outbound of the config before it starts anything, and
/// the first that fails ends the whole start: «initialize outbound[3]: invalid
/// public_key» left a subscription of six servers dead because of one entry
/// (Android report 3UAWQN, 2026-12-25: another provider's key with a
/// placeholder server whose REALITY key was empty). The parser drops what it
/// can tell in advance (ProxyParser.usableReality); this is for the rest of
/// that class, whatever the core refuses in one server: the start is tried
/// again without it, and the log names the server with the core's words.
///
/// Here the app also has the core check a config before it keeps it, when a
/// key is added and at every refresh (Android checks nothing there), so one
/// such server kept the whole key from being added or refreshed: `generate`
/// is that check, which leaves the refused server out and generates again.
enum OutboundSkip {
    /// No more servers than this are left out of one start: beyond it the key itself is wrong, and the error is shown.
    static let max = 8

    private static let groups: Set<String> = ["selector", "urltest"]
    private static let notServers: Set<String> = ["selector", "urltest", "direct", "block", "dns"]

    /// The core's words: «initialize outbound[3]: invalid public_key» when it
    /// sets a server up, «decode config: outbounds[3].transport: unknown
    /// transport type: xhttp» when it reads the config (taken from the core
    /// itself). The number is the outbound's place in the config it was given.
    private static let refusal = try! NSRegularExpression(
        pattern: #"(?:initialize outbound|\boutbounds)\[(\d+)\](?:\.([^\s:]+))?(?:: (.*))?"#, options: [.dotMatchesLineSeparators]
    )

    private static func parts(_ error: String) -> (index: Int, field: String, words: String)? {
        guard let match = refusal.firstMatch(in: error, range: NSRange(error.startIndex..., in: error)) else { return nil }
        func group(_ number: Int) -> String { Range(match.range(at: number), in: error).map { String(error[$0]) } ?? "" }
        return Int(group(1)).map { ($0, group(2), group(3)) }
    }

    /// Which outbound of the config the core refused, by its error; nil for any other error.
    static func failedIndex(_ error: String) -> Int? { parts(error)?.index }

    /// The core's own words about that outbound, for a log line.
    static func reason(_ error: String) -> String {
        guard let parts = parts(error), !parts.words.isEmpty else { return String(error.prefix(160)) }
        return String((parts.field.isEmpty ? parts.words : "\(parts.field): \(parts.words)").prefix(160))
    }

    struct Result: Equatable {
        let config: String
        let tag: String
    }

    /// `config` without its outbound number `index`; nil when that is no way
    /// out: no such outbound, not a server (a group, direct), or the last
    /// server of a group, since a start with nothing to go through is no start.
    static func without(_ config: String, index: Int) -> Result? {
        guard let root = JSON.object(config), let outbounds = root["outbounds"] as? [Any],
              index >= 0, index < outbounds.count, let failed = outbounds[index] as? [String: Any]
        else { return nil }
        let tag = failed.str("tag")
        if tag.isEmpty || notServers.contains(failed.str("type")) { return nil }
        guard let without = remove(root, [tag]) else { return nil }
        return Result(config: without, tag: tag)
    }

    /// The place among the config's servers (the groups, direct and the like
    /// are not counted) of its outbound number `index`; nil when that one is no
    /// server. ConfigGenerator writes the servers in the order it was given
    /// them, so this is the place in its input too.
    static func serverPosition(_ config: String, index: Int) -> Int? {
        guard let outbounds = JSON.object(config)?["outbounds"] as? [Any], index >= 0, index < outbounds.count,
              let failed = outbounds[index] as? [String: Any], !notServers.contains(failed.str("type"))
        else { return nil }
        return outbounds[..<index].filter { !notServers.contains((($0 as? [String: Any]) ?? [:]).str("type")) }.count
    }

    struct Generated {
        let config: GeneratedConfig
        /// The servers it was generated from: all of them but those left out.
        let proxies: [ProxyConfig]
        /// The servers the core refused, with its words.
        let leftOut: [LeftOut]
    }

    struct LeftOut: Equatable {
        let tag: String
        let reason: String
    }

    /// The core's own check of a config; nil when it takes it.
    static func coreCheck(_ config: String) -> NSError? {
        var error: NSError?
        LibboxCheckConfig(config, &error)
        return error
    }

    /// The config of `proxies` that the core takes: generated, checked, and
    /// when the core refuses one server, generated again without it, up to
    /// `max` servers. Any other error of the check, or one that leaves no way
    /// out (the only server, not a server), is thrown as it came.
    static func generate(_ proxies: [ProxyConfig], check: (String) -> NSError? = coreCheck) throws -> Generated {
        var kept = proxies
        var leftOut: [LeftOut] = []
        while true {
            let generated = try ConfigGenerator.generateFull(kept)
            guard let error = check(generated.singbox) else {
                return Generated(config: generated, proxies: kept, leftOut: leftOut)
            }
            let words = error.localizedDescription
            guard leftOut.count < max, kept.count > 1, let index = failedIndex(words),
                  let position = serverPosition(generated.singbox, index: index), position < kept.count
            else { throw error }
            let gone = kept.remove(at: position)
            leftOut.append(LeftOut(tag: gone.tag, reason: LogPrivacy.redactLinks(reason(words))))
            NSLog("[VPN4TV] skipping '\(gone.tag)': the core refused it: \(LogPrivacy.redactLinks(reason(words)))")
        }
    }

    private static func remove(_ root: [String: Any], _ tags: Set<String>) -> String? {
        guard let outbounds = root["outbounds"] as? [Any] else { return nil }
        var kept: [[String: Any]] = []
        for entry in outbounds {
            guard var outbound = entry as? [String: Any] else { continue }
            let type = outbound.str("type")
            if tags.contains(outbound.str("tag")), !notServers.contains(type) { continue }
            if groups.contains(type) {
                let members = outbound.arr("outbounds") ?? []
                let left = members.filter { !tags.contains(($0 as? String) ?? "") }
                if !members.isEmpty, left.isEmpty { return nil }
                outbound["outbounds"] = left
                if tags.contains(outbound.str("default")) { outbound["default"] = nil }
            }
            kept.append(outbound)
        }
        var without = root
        without["outbounds"] = kept
        return BridgeAuth.serialize(without)
    }
}
