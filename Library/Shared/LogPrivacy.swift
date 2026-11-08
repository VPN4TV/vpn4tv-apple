import Foundation

/// VPN4TV: what the logs may hold, as Android's LogPrivacy (Google's core app
/// quality, Sensitive_Data_Logging: no personal or sensitive user data in the
/// system log or in an app's own log). Keys, the links they come from and the
/// sites the VPN carries stay out of the system log, of the log screen and of
/// the file its Share sends.
///
/// - The core's level is warn in release builds. At info it writes a line per
///   connection with the site's name ("outbound connection to youtube.com:443")
///   and per DNS answer. The core hands a log reader every line it makes, with
///   the configured level beside them, and the reader cuts below it
///   (CommandClient). Debug builds keep info.
/// - The Xray bridge logs to the extension's stdout: release builds run it at
///   warning without the access log (on by default, a line per site).
/// - The core's error lines still name the site that failed; the log screen
///   takes the name out ([redactCoreLine]).
/// - A link in a line for the system log keeps its scheme and the host of an
///   http(s) link ([link]).
public enum LogPrivacy {
    public static let isDebugBuild: Bool = {
        #if DEBUG
            return true
        #else
            return false
        #endif
    }()

    /// The core's log level: info in debug builds, warn otherwise.
    public static func coreLevel(debug: Bool = isDebugBuild) -> String {
        debug ? "info" : "warn"
    }

    /// The sing-box config with the log level of this build; the rest as it was.
    public static func applyCoreLevel(_ config: String, debug: Bool = isDebugBuild) -> String {
        guard var root = JSON.object(config) else { return config }
        var log = root["log"] as? [String: Any] ?? [:]
        let level = coreLevel(debug: debug)
        if log["level"] as? String == level { return config }
        log["level"] = level
        root["log"] = log
        return JSON.string(root)
    }

    /// The Xray bridge's log: errors and warnings; release builds without the
    /// access log and the DNS log.
    public static func xrayLog(debug: Bool = isDebugBuild) -> [String: Any] {
        debug ? ["loglevel": "warning"] : ["loglevel": "warning", "access": "none", "dnsLog": false]
    }

    private static let hidden = "…"

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern)
    }

    // The site in the core's lines: "connection to <site>" (open, inbound,
    // outbound, packet), "to fake destination <name>:", DNS failures for a
    // name, and lookups (the core's and Go's "lookup <name> on <server>").
    // Info lines of debug builds besides: DNS answers ("exchanged A <name> …"),
    // the app a connection came from and the Wi-Fi network.
    private static let connectionTo = regex(#"(connection to )\S+"#)
    private static let fakeDestination = regex(#"(to fake destination )[^\s:]+"#)
    private static let dnsFailure = regex(#"((?:exchange failed for|response rejected for) )[^\s:]+"#)
    private static let lookup = regex(#"\b(lookup (?:(?:failed|succeed|rejected|missed) for )?)[^\s:]+"#)
    private static let dnsAnswer = regex(#"\b((?:exchanged|cached|optimistic|refreshed|rejected) [A-Z0-9]+ )\S.*"#)
    private static let appOrNetwork = regex(#"((?:found package name|found process path|WIFI state changed): ).*"#)

    /// A line of the core's log without the name or address of the site it is about.
    public static func redactCoreLine(_ line: String) -> String {
        guard line.contains("connection to") || line.contains("fake destination") ||
            line.contains(" for ") || line.contains("lookup ") || line.contains("dns: ") ||
            line.contains("found ") || line.contains("WIFI ")
        else { return line }
        var out = line
        for pattern in [connectionTo, fakeDestination, dnsFailure, lookup, dnsAnswer, appOrNetwork] {
            out = pattern.stringByReplacingMatches(
                in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "$1" + hidden
            )
        }
        return out
    }

    // scheme://[user@]host[:port][path?query#fragment]
    private static let anyLink = regex(#"\b([a-zA-Z][a-zA-Z0-9+.\-]*)://([^\s/?#@"'<>]*@)?([^\s/?#:"'<>]*)[^\s"'<>]*"#)

    /// [url] for a log line: http and https keep the host (which server was
    /// asked), every other scheme only its name — a vless://, ss:// or
    /// ssconf:// link is a key, server included.
    public static func link(_ url: String?) -> String {
        guard let url, !url.isEmpty else { return "" }
        guard let match = anyLink.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) else { return hidden }
        return shorten(match, in: url)
    }

    /// [text] (an error message, say) with every link in it cut as [link] cuts it.
    public static func redactLinks(_ text: String?) -> String {
        guard let text, !text.isEmpty else { return "" }
        guard text.contains("://") else { return text }
        var out = ""
        var rest = text.startIndex
        for match in anyLink.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            out += text[rest ..< range.lowerBound]
            out += shorten(match, in: text)
            rest = range.upperBound
        }
        return out + text[rest...]
    }

    /// A failure around a key or a config, for a log line: the error's type and
    /// its message with links cut as [link] cuts them, at most 300 characters.
    public static func error(_ error: Error?) -> String {
        guard let error else { return "" }
        return "\(type(of: error)): \(redactLinks(error.localizedDescription).prefix(300))"
    }

    private static func shorten(_ match: NSTextCheckingResult, in text: String) -> String {
        let scheme = group(match, 1, in: text)
        let host = group(match, 3, in: text)
        let web = scheme.caseInsensitiveCompare("http") == .orderedSame || scheme.caseInsensitiveCompare("https") == .orderedSame
        return web ? "\(scheme)://\(host)/\(hidden)" : "\(scheme)://\(hidden)"
    }

    private static func group(_ match: NSTextCheckingResult, _ index: Int, in text: String) -> String {
        guard let range = Range(match.range(at: index), in: text) else { return "" }
        return String(text[range])
    }
}
