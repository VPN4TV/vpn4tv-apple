import Foundation

public extension Notification.Name {
    /// VPN4TV: the share extension saved a key for the app (VPN4TVShareInbox):
    /// posted in the app, on the main queue, while it runs.
    static let vpn4tvSharedKey = Notification.Name("vpn4tvSharedKey")
}

/// VPN4TV: a key shared to VPN4TV from another app (Telegram, Safari, Notes:
/// «Поделиться» → VPN4TV, the share extension) waits in the App Group's
/// container until the app adds it the way a pasted key is added
/// (ManualImporter, VPN4TVKeyImport): when it opens or comes to the front, or
/// at once while it runs (a Darwin notification from the extension). So the
/// extension stays light: no core (Libbox), no network, no database, nothing
/// sent before the data notice was accepted. The extension cannot open the
/// app: NSExtensionContext.open is for the Today and iMessage extensions, and
/// reaching UIApplication from an extension is not public API.
///
/// This file is compiled into Library and into ShareExtension
/// (project.pbxproj, the Library folder's exception for ShareExtension): it
/// must keep needing nothing but Foundation.
public enum VPN4TVShareInbox {
    /// A key waiting for the app, oldest first.
    public struct Item: Equatable {
        public let file: URL
        public let text: String
    }

    /// What a text holds, read lightly as the extension can (the app reads it
    /// with ProxyParser: ManualImporter.preview).
    public enum Summary: Equatable {
        /// Server keys (vless://, ss://, …), so many.
        case servers(Int)
        /// A key's link (https://), at this host: its servers come with it.
        case link(String)
        /// A whole configuration (JSON, WireGuard, AmneziaVPN, a base64 list).
        case key
        case notAKey
    }

    // MARK: - what was shared

    /// The text of shared, dragged or pasted items: a link as it is (not a
    /// file's), else plain text; one line per item, each once.
    public static func text(from providers: [NSItemProvider]) async -> String? {
        var texts: [String] = []
        for provider in providers {
            if let text = await text(of: provider) {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, !texts.contains(trimmed) {
                    texts.append(trimmed)
                }
            }
        }
        return texts.isEmpty ? nil : texts.joined(separator: "\n")
    }

    private static func text(of provider: NSItemProvider) async -> String? {
        if provider.canLoadObject(ofClass: URL.self) {
            let url: URL? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    continuation.resume(returning: url)
                }
            }
            if let url, !url.isFileURL {
                return url.absoluteString
            }
        }
        if provider.canLoadObject(ofClass: String.self) {
            return await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: String.self) { text, _ in
                    continuation.resume(returning: text)
                }
            }
        }
        return nil
    }

    // MARK: - what it holds

    /// Server keys ProxyParser reads, one per line.
    private static let serverSchemes = [
        "vless://", "vmess://", "trojan://", "ss://", "ssconf://", "hysteria2://", "hy2://",
        "wg://", "awg://", "tt://", "naive+https://", "naive+quic://", "hysteria://", "tuic://",
    ]

    /// The key in what was shared, dropped or pasted: a whole configuration
    /// as it is; else its lines that are keys or links, and the keys and
    /// links that begin a word in its other lines (a whole message: «Ваш
    /// ключ: vless://…»), each once, one per line. Nothing found: the text as
    /// it is, not a key.
    public static func keyText(in shared: String) -> (text: String, summary: Summary) {
        let trimmed = shared.trimmingCharacters(in: .whitespacesAndNewlines)
        if isConfiguration(lines(of: trimmed)) {
            return (trimmed, .key)
        }
        var found: [String] = []
        func keep(_ key: String) {
            if !found.contains(key) {
                found.append(key)
            }
        }
        for line in trimmed.split(whereSeparator: \.isNewline) {
            let entry = line.trimmingCharacters(in: .whitespaces)
            if beginsKey(entry) {
                // Whole: a key's name after # may hold spaces.
                keep(entry)
                continue
            }
            for word in entry.components(separatedBy: .whitespaces) {
                let candidate = word.trimmingCharacters(in: wordPunctuation)
                if beginsKey(candidate) {
                    keep(candidate)
                }
            }
        }
        guard !found.isEmpty else {
            return (trimmed, .notAKey)
        }
        let text = found.joined(separator: "\n")
        return (text, summary(of: text))
    }

    /// Quotes, brackets and the punctuation of a sentence around a word.
    private static let wordPunctuation = CharacterSet(charactersIn: "«»\"'“”‘’„()[]<>{},.;:!?")

    private static func beginsKey(_ word: String) -> Bool {
        let lower = word.lowercased()
        return serverSchemes.contains { word.hasPrefix($0) }
            || ["https://", "http://", "vpn4tv://", "vpn://"].contains { lower.hasPrefix($0) }
    }

    /// As ManualImporter takes a paste: every line on its own, our vpn4tv://
    /// link replaced by what it wraps, a link fetched, the rest read by
    /// ProxyParser.
    public static func summary(of text: String) -> Summary {
        let entries = lines(of: text)
        guard !entries.isEmpty else {
            return .notAKey
        }
        if let link = entries.first(where: isLink) {
            return .link(URL(string: link)?.host ?? link)
        }
        let servers = entries.filter { line in serverSchemes.contains { line.hasPrefix($0) } }.count
        if servers > 0 {
            return .servers(servers)
        }
        return isConfiguration(entries) ? .key : .notAKey
    }

    private static func isLink(_ entry: String) -> Bool {
        let lower = entry.lowercased()
        return lower.hasPrefix("https://") || lower.hasPrefix("http://")
    }

    private static func lines(of text: String) -> [String] {
        func split(_ text: String) -> [String] {
            text.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }
        return split(text).flatMap { line in
            unwrapVpn4tvLink(line).map(split) ?? [line]
        }
    }

    /// vpn4tv://<base64url>[#name] (ProxyParser.decodeVpn4tvLink).
    private static func unwrapVpn4tvLink(_ line: String) -> String? {
        guard line.lowercased().hasPrefix("vpn4tv://") else {
            return nil
        }
        var payload = String(line.dropFirst("vpn4tv://".count))
        if let hash = payload.firstIndex(of: "#") {
            payload = String(payload[payload.startIndex ..< hash])
        }
        guard let decoded = base64Text(payload), decoded.contains("://") || decoded.hasPrefix("{") else {
            return nil
        }
        return decoded
    }

    private static func base64Text(_ text: String) -> String? {
        var base64 = text.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        guard !base64.isEmpty else {
            return nil
        }
        while base64.count % 4 != 0 {
            base64 += "="
        }
        guard let data = Data(base64Encoded: base64), let decoded = String(data: data, encoding: .utf8) else {
            return nil
        }
        return decoded.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A configuration ProxyParser takes whole: sing-box or Xray JSON, a
    /// WireGuard file, an AmneziaVPN key, a base64 list of keys.
    private static func isConfiguration(_ entries: [String]) -> Bool {
        let joined = entries.joined(separator: "\n")
        if joined.hasPrefix("{") || joined.hasPrefix("vpn://") || joined.contains("[Interface]") {
            return true
        }
        guard entries.count == 1, let decoded = base64Text(joined) else {
            return false
        }
        return decoded.contains("://")
    }

    // MARK: - the inbox

    /// Larger is not a key.
    private static let largest = 1 << 20

    private static var groupID: String? {
        Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String
    }

    /// The tests' folder in place of the App Group's.
    nonisolated(unsafe) static var testDirectory: URL?

    private static var directory: URL? {
        if let testDirectory {
            return testDirectory
        }
        guard let groupID, let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) else {
            return nil
        }
        return container.appendingPathComponent("ShareInbox", isDirectory: true)
    }

    /// The extension: keeps a key for the app; false when it could not.
    /// The same key twice waits once.
    @discardableResult
    public static func save(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= largest, let directory else {
            return false
        }
        if pending().contains(where: { $0.text == trimmed }) {
            return true
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // Named by the time it came: the names sort as the keys came.
            let name = String(format: "%015.0f", (Date().timeIntervalSince1970 * 1000).rounded()) + "-" + UUID().uuidString + ".txt"
            try Data(trimmed.utf8).write(to: directory.appendingPathComponent(name), options: .atomic)
            return true
        } catch {
            NSLog("[VPN4TV] share inbox: \(error.localizedDescription)")
            return false
        }
    }

    /// The keys waiting, oldest first.
    public static func pending() -> [Item] {
        guard let directory, let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return []
        }
        return names.filter { $0.hasSuffix(".txt") && !$0.hasPrefix(".") }.sorted().compactMap { name in
            let file = directory.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: file), let text = String(data: data, encoding: .utf8) else {
                return nil
            }
            return Item(file: file, text: text)
        }
    }

    public static var hasPending: Bool {
        !pending().isEmpty
    }

    /// The app: a key it has tried to add, whatever came of it.
    public static func remove(_ item: Item) {
        try? FileManager.default.removeItem(at: item.file)
    }

    // MARK: - telling the app

    private static var notificationName: String? {
        groupID.map { "\($0).sharedKey" }
    }

    /// The extension: tells a running app that a key came.
    public static func notifyApp() {
        guard let notificationName else { return }
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(notificationName as CFString),
            nil, nil, true
        )
    }

    private static let observation: Void = {
        guard let notificationName else { return }
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            nil,
            { _, _, _, _, _ in
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .vpn4tvSharedKey, object: nil)
                }
            },
            notificationName as CFString,
            nil,
            .deliverImmediately
        )
    }()

    /// The app: posts `vpn4tvSharedKey` whenever the extension says a key
    /// came, from now on.
    public static func startObserving() {
        _ = observation
    }
}
