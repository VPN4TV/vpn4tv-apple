import Foundation

/// VPN4TV: "Russia direct" (Android 5.4.0, RussiaDirect.kt): Russian names and
/// Russian IPv4 addresses leave through the device's own network, everything
/// else goes as before.
///
/// The owner's rules (2026-10-31): our exits must not show up at Russian
/// services, so a Russian name goes direct at any address and a Russian IPv4
/// goes direct with or without a name; names blocked in Russia (the exceptions)
/// stay on the VPN; plain BitTorrent goes direct always, the "Everything
/// through VPN" toggle included (DMCA). Appended after the rules already there,
/// in this order:
///  1. {protocol: bittorrent} → direct
///  2. and[M, E] → direct, where M = geosite-category-ru or the built-in
///     suffixes and E = not an exception
///  3. and[geoip-ru, E, IPv4] → direct
/// IPv6 without a Russian name keeps going through the VPN: a Russian IPv6
/// sent direct breaks on networks without IPv6. A profile made only of
/// TCP-only bridges refuses UDP with {network: udp, action: reject}; that rule
/// moves after ours, so Russian UDP and torrents still go direct there.
///
/// DNS: Russian names resolve at Yandex (dns-ru, TCP, dialed directly), and
/// their AAAA/HTTPS/SVCB queries get an empty answer here; both rules go ahead
/// of the HTTPS/SVCB reject and the fakeip rule. Without verified rule-set
/// files M is the suffixes alone and rule 3 is left out ("on (suffixes)").
///
/// Applied in the extension at every start and reload on top of the config
/// the app's transforms produced (RussiaDirectRuntime), so old and local
/// profiles and a start from the system's snapshot of the start options get it
/// too, and the toggle needs no subscription refresh. Only configs of our own
/// shape are touched; a foreign sing-box config comes back unchanged.
/// Foundation only: the stand outside the project compiles it as is.
public enum RussiaDirect {
    private static let select = "select"
    private static let direct = "direct"
    private static let dnsRemote = "dns-remote"
    private static let dnsDirect = "dns-direct"
    private static let dnsFakeip = "dns-fakeip"
    private static let bittorrent = "bittorrent"

    static var geosite: String {
        RussiaDirectLists.geosite.tag
    }

    static var geoip: String {
        RussiaDirectLists.geoip.tag
    }

    /// Absolute paths of the verified rule-set files.
    public struct Sets: Equatable {
        public let geosite: String
        public let geoip: String

        public init(geosite: String, geoip: String) {
            self.geosite = geosite
            self.geoip = geoip
        }
    }

    public struct Options {
        /// Nil: Russia direct is wanted. Otherwise why it is not ("user",
        /// "head"), for the log line; plain BitTorrent still goes direct.
        public var offReason: String?
        /// Verified rule-set files; nil routes Russian names by the built-in suffixes alone.
        public var sets: Sets?
        /// dns-ru did not answer this session: our DNS rule resolves through dns-direct.
        public var dnsRuFallback: Bool
        /// More names kept on the VPN, from the subscription server.
        public var extraExceptions: [String]

        public init(offReason: String? = nil, sets: Sets? = nil, dnsRuFallback: Bool = false, extraExceptions: [String] = []) {
            self.offReason = offReason
            self.sets = sets
            self.dnsRuFallback = dnsRuFallback
            self.extraExceptions = extraExceptions
        }
    }

    /// `json`: what to start. `applied`: the Russian rules are in it, not only
    /// the torrent rule. `usesDnsRu`: dns-ru is in it, so its self-check is
    /// worth running. `state`: the summary for the log line.
    public struct Result {
        public let json: String
        public let state: String
        public let applied: Bool
        public let usesDnsRu: Bool
    }

    /// The time zones where "Everything through VPN" is on until the user picks
    /// a side: Russian sites are blocked locally there.
    public static let ukrainianTimeZones: Set<String> = ["Europe/Kyiv", "Europe/Kiev", "Europe/Uzhgorod", "Europe/Zaporozhye"]

    public static func inUkrainianTimeZone() -> Bool {
        ukrainianTimeZones.contains(TimeZone.current.identifier)
    }

    public static func apply(_ json: String, _ options: Options) -> Result {
        guard var root = JSON.object(json) else {
            return Result(json: json, state: "off (not a JSON object)", applied: false, usesDnsRu: false)
        }
        if let notOurs = notOursReason(root) {
            return Result(json: json, state: "off (not ours: \(notOurs))", applied: false, usesDnsRu: false)
        }

        var route = root["route"] as? [String: Any] ?? [:]
        var routeRules = route["rules"] as? [Any] ?? []
        routeRules.append(["protocol": [bittorrent], "action": "route", "outbound": direct] as [String: Any])

        // Our DNS rules carry query_type, which takes the core out of its
        // legacy DNS mode; there a few old rule fields fail the start.
        if let off = options.offReason ?? legacyDnsReason(root).map({ "legacy: \($0)" }) {
            keepUdpRejectLast(&routeRules)
            route["rules"] = routeRules
            root["route"] = route
            guard let text = serialize(root) else {
                return Result(json: json, state: "off (error: the config does not serialize)", applied: false, usesDnsRu: false)
            }
            return Result(json: text, state: "off (\(off)); torrents direct", applied: false, usesDnsRu: false)
        }

        let sets = options.sets
        var exceptions: [String] = []
        for name in RussiaDirectLists.exceptions + options.extraExceptions where !exceptions.contains(name) {
            exceptions.append(name)
        }
        func m() -> [String: Any] {
            var m: [String: Any] = [:]
            if sets != nil { m["rule_set"] = [geosite] }
            m["domain_suffix"] = RussiaDirectLists.suffixes
            return m
        }
        func e() -> [String: Any] {
            ["domain_suffix": exceptions, "invert": true]
        }

        var dns = root["dns"] as? [String: Any] ?? [:]
        let dnsServer = options.dnsRuFallback ? dnsDirect : RussiaDirectLists.dnsRuTag
        if !options.dnsRuFallback {
            // Last: dns-remote stays the first server, the default one. No
            // detour: the core dials a DNS server without one directly.
            var servers = dns["servers"] as? [Any] ?? []
            servers.append([
                "type": RussiaDirectLists.dnsRuType,
                "tag": RussiaDirectLists.dnsRuTag,
                "server": RussiaDirectLists.dnsRuServer,
            ] as [String: Any])
            dns["servers"] = servers
        }
        var dnsRules = dns["rules"] as? [Any] ?? []
        let at = dnsRules.firstIndex { ($0 as? [String: Any]).map(isFakeDnsRule) ?? false } ?? dnsRules.count
        dnsRules.insert(contentsOf: [
            // No rcode: an empty NOERROR, so Russian names get A records only
            // (no IPv6 stalls) and no HTTPS hints.
            allOf([["query_type": ["AAAA", "HTTPS", "SVCB"]], m(), e()], ["action": "predefined"]),
            allOf([m(), e()], ["action": "route", "server": dnsServer]),
        ], at: at)
        dns["rules"] = dnsRules
        root["dns"] = dns

        routeRules.append(allOf([m(), e()], ["action": "route", "outbound": direct]))
        if let sets {
            routeRules.append(allOf([["rule_set": [geoip]], e(), ["ip_version": 4]], ["action": "route", "outbound": direct]))
            var ruleSets = route["rule_set"] as? [Any] ?? []
            ruleSets.append(localRuleSet(geosite, sets.geosite))
            ruleSets.append(localRuleSet(geoip, sets.geoip))
            route["rule_set"] = ruleSets
        }
        keepUdpRejectLast(&routeRules)
        route["rules"] = routeRules
        root["route"] = route

        guard let text = serialize(root) else {
            return Result(json: json, state: "off (error: the config does not serialize)", applied: false, usesDnsRu: false)
        }
        var details: [String] = []
        if sets == nil { details.append("suffixes") }
        if options.dnsRuFallback { details.append("dns-direct") }
        let state = details.isEmpty ? "on" : "on (\(details.joined(separator: ", ")))"
        return Result(json: text, state: state, applied: true, usesDnsRu: !options.dnsRuFallback)
    }

    /// Nil when `root` has our shape: the "select" selector and the "direct"
    /// outbound, dns-remote and dns-direct, and nothing of ours yet. A foreign
    /// config (a sing-box JSON imported as is) is left alone, and applying
    /// twice changes nothing.
    static func notOursReason(_ root: [String: Any]) -> String? {
        guard let outbounds = root["outbounds"] as? [Any] else { return "no outbounds" }
        if !containsObject(outbounds, where: { $0.str("type") == "selector" && $0.str("tag") == select }) {
            return "no selector \"\(select)\""
        }
        if !containsObject(outbounds, where: { $0.str("type") == "direct" && $0.str("tag") == direct }) {
            return "no outbound \"\(direct)\""
        }
        guard let dns = root["dns"] as? [String: Any] else { return "no dns" }
        guard let servers = dns["servers"] as? [Any] else { return "no dns servers" }
        let serverTags = tags(servers)
        if !serverTags.contains(dnsRemote) || !serverTags.contains(dnsDirect) { return "no \(dnsRemote)/\(dnsDirect)" }
        if serverTags.contains(RussiaDirectLists.dnsRuTag) { return "has \(RussiaDirectLists.dnsRuTag)" }
        guard let route = root["route"] as? [String: Any] else { return "no route" }
        let ruleSetTags = (route["rule_set"] as? [Any]).map(tags) ?? []
        if ruleSetTags.contains(geosite) || ruleSetTags.contains(geoip) { return "has the Russian rule sets" }
        if let rules = route["rules"] as? [Any], containsObject(rules, where: { rule in
            ((rule["protocol"] as? [Any])?.contains { ($0 as? String) == bittorrent } ?? false)
                || (rule["protocol"] as? String) == bittorrent
        }) {
            return "has a \(bittorrent) rule"
        }
        return nil
    }

    /// Why the core would refuse `root`'s DNS rules once ours take it out of
    /// the legacy DNS mode, or nil: a strategy in a rule action, an address
    /// filter or response field without match_response, or a rule set (it may
    /// hold addresses only, which the new mode refuses in DNS rules).
    static func legacyDnsReason(_ root: [String: Any]) -> String? {
        guard let rules = (root["dns"] as? [String: Any])?["rules"] as? [Any] else { return nil }
        for (i, item) in rules.enumerated() {
            guard let rule = item as? [String: Any] else { continue }
            if let field = legacyField(rule) { return "dns.rules[\(i)].\(field)" }
        }
        return nil
    }

    private static let addressAndResponseFields = [
        "ip_cidr", "ip_is_private", "ip_accept_any",
        "response_rcode", "response_answer", "response_ns", "response_extra",
    ]

    private static func legacyField(_ rule: [String: Any]) -> String? {
        let strategy = rule.str("strategy")
        if !strategy.isEmpty, strategy != "as_is" { return "strategy" }
        if isTrue(rule["rule_set_ip_cidr_accept_empty"]) { return "rule_set_ip_cidr_accept_empty" }
        if rule.str("type") == "logical" {
            guard let sub = rule["rules"] as? [Any] else { return nil }
            for (j, item) in sub.enumerated() {
                guard let subRule = item as? [String: Any] else { continue }
                if let field = legacyField(subRule) { return "rules[\(j)].\(field)" }
            }
            return nil
        }
        if isTrue(rule["match_response"]) { return nil }
        for field in addressAndResponseFields where present(rule[field]) {
            return field
        }
        if present(rule["rule_set"]) { return "rule_set" }
        return nil
    }

    /// A JSON true (or "true"), as org.json's optBoolean reads it.
    private static func isTrue(_ value: Any?) -> Bool {
        if let number = value as? NSNumber, isBoolean(number) { return number.boolValue }
        if let text = value as? String { return text.lowercased() == "true" }
        return false
    }

    private static func present(_ value: Any?) -> Bool {
        switch value {
        case nil, is NSNull:
            return false
        case let number as NSNumber:
            return isBoolean(number) ? number.boolValue : true
        case let array as [Any]:
            return !array.isEmpty
        case let text as String:
            return !text.isEmpty
        default:
            return true
        }
    }

    private static func isBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    /// A profile made only of bridges that carry TCP only refuses UDP with a
    /// {network: udp, action: reject} rule. Ours go ahead of it, so there too
    /// Russian UDP and torrents go direct and only the rest of the UDP is refused.
    static func keepUdpRejectLast(_ rules: inout [Any]) {
        guard let at = rules.firstIndex(where: { ($0 as? [String: Any]).map(isUdpReject) ?? false }),
              at != rules.count - 1 else { return }
        let rule = rules.remove(at: at)
        rules.append(rule)
    }

    private static func isUdpReject(_ rule: [String: Any]) -> Bool {
        rule.str("action") == "reject" && rule.str("network") == "udp" && rule.count == 2
    }

    /// The HTTPS/SVCB reject or the fakeip rule: ours go ahead of the first of them.
    private static func isFakeDnsRule(_ rule: [String: Any]) -> Bool {
        if rule.str("server") == dnsFakeip { return true }
        guard let queryTypes = rule["query_type"] as? [Any] else { return false }
        let types = Set(queryTypes.map { ($0 as? String) ?? (($0 as? NSNumber)?.stringValue ?? "") })
        return rule.str("action") == "reject" && types == ["HTTPS", "SVCB"]
    }

    private static func allOf(_ rules: [[String: Any]], _ fields: [String: Any]) -> [String: Any] {
        var rule: [String: Any] = ["type": "logical", "mode": "and", "rules": rules]
        for (key, value) in fields {
            rule[key] = value
        }
        return rule
    }

    private static func localRuleSet(_ tag: String, _ path: String) -> [String: Any] {
        ["tag": tag, "type": "local", "format": "binary", "path": path]
    }

    private static func tags(_ array: [Any]) -> Set<String> {
        Set(array.compactMap { ($0 as? [String: Any])?.str("tag") })
    }

    private static func containsObject(_ array: [Any], where predicate: ([String: Any]) -> Bool) -> Bool {
        array.contains { ($0 as? [String: Any]).map(predicate) ?? false }
    }

    /// Compact, as the core gets it; key order means nothing to it.
    private static func serialize(_ root: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(root),
              let data = try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
