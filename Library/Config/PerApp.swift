import Foundation

/// VPN4TV: chosen programs of the Mac past the VPN, or only they through it, as in our former program for the Mac and in
/// the one for Windows. The core asks whose a connection is (ExtensionPlatformInterface.findConnectionOwner) as soon as a
/// rule names a program.
public enum PerApp {
    public enum Mode: String, CaseIterable, Sendable {
        case off
        /// The chosen ones go direct.
        case exclude
        /// Only the chosen ones go through the VPN.
        case include
    }

    /// The program as the rule names it: everything that runs from inside its bundle, wherever the bundle lies. A browser
    /// connects by a helper of its own in there, not by the program itself. Safari's connections are made by the
    /// system's WebKit service, outside of it: one for every program that shows web pages with WebKit.
    static func patterns(_ bundles: [String]) -> [String] {
        bundles.flatMap { path -> [String] in
            let name = (path as NSString).lastPathComponent
            guard name.hasSuffix(".app"), name.count > 4 else { return [] }
            let own = "/" + NSRegularExpression.escapedPattern(for: name) + "/"
            return name == "Safari.app" ? [own, "/com\\.apple\\.WebKit\\.Networking\\.xpc/"] : [own]
        }
    }

    /// The rule goes after the reading of the protocol, the DNS and the local network, and before every rule that decides by
    /// the address. A configuration without our outbounds (a foreign one, imported as is) is returned unchanged.
    public static func apply(_ jsonText: String, mode: Mode, bundles: [String]) -> String {
        let patterns = patterns(bundles)
        guard mode != .off, !patterns.isEmpty,
              var root = JSON.object(jsonText), var route = root["route"] as? [String: Any],
              var rules = route["rules"] as? [[String: Any]],
              let outbounds = root["outbounds"] as? [[String: Any]], outbounds.contains(where: { $0.str("tag") == "direct" }),
              let through = route["final"] as? String, through != "direct",
              !rules.contains(where: { $0["process_path_regex"] != nil })
        else { return jsonText }
        func goesFirst(_ rule: [String: Any]) -> Bool {
            rule.str("action") == "sniff" || rule.str("action") == "hijack-dns" || rule["ip_is_private"] as? Bool == true
                || (rule["rules"] as? [[String: Any]])?.contains(where: { $0["ip_is_private"] as? Bool == true }) == true
        }
        rules.insert([
            "process_path_regex": patterns, "action": "route", "outbound": mode == .exclude ? "direct" : through,
        ], at: rules.firstIndex { !goesFirst($0) } ?? rules.count)
        route["rules"] = rules
        if mode == .include { route["final"] = "direct" }
        root["route"] = route
        return JSON.string(root)
    }
}

#if os(macOS)
    import GRDB

    public extension PerApp {
        /// What the person had chosen in our former program for the Mac, which hands over the keys alone: its settings lie in
        /// the folder of its data, out of reach for the App Store's variant. Once: a choice made here is not touched.
        static func takeOver() async {
            guard await !SharedPreferences.perAppTakenOver.get() else { return }
            await SharedPreferences.perAppTakenOver.set(true)
            let database = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/VPN4TV/settings.db")
            guard await SharedPreferences.perAppBundles.get().isEmpty, let (mode, bundles) = former(database) else { return }
            await SharedPreferences.perAppMode.set(mode.rawValue)
            await SharedPreferences.perAppBundles.set(bundles)
        }

        internal static func former(_ database: URL) -> (mode: Mode, bundles: [String])? {
            guard FileManager.default.fileExists(atPath: database.path) else { return nil }
            var configuration = Configuration()
            configuration.readonly = true
            let kept = try? DatabaseQueue(path: database.path, configuration: configuration).read { db in
                try String.fetchOne(db, sql: "SELECT CAST(data AS TEXT) FROM preferences WHERE name = 'vpn4tv-per-app'")
            }
            guard let text = kept ?? nil, let chosen = JSON.object(text), let mode = Mode(rawValue: chosen.str("mode")), mode != .off,
                  let names = chosen["apps"] as? [String], !names.isEmpty else { return nil }
            // It kept the names of processes: «Google Chrome Helper (Renderer)» is of Google Chrome.
            var bundles: [String] = []
            for name in names {
                let program = name.replacingOccurrences(of: #" Helper( \(.*\))?$"#, with: "", options: .regularExpression)
                let places = ["/Applications", "/System/Applications", FileManager.default.homeDirectoryForCurrentUser.path + "/Applications"].map { "\($0)/\(program).app" }
                let bundle = places.first { FileManager.default.fileExists(atPath: $0) } ?? places[0]
                if !program.isEmpty, !bundles.contains(bundle) { bundles.append(bundle) }
            }
            return bundles.isEmpty ? nil : (mode, bundles)
        }
    }
#endif
