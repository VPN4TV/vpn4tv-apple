import Foundation

/// VPN4TV: files keys are given out in: .conf of WireGuard and AmneziaWG, .vpn of Amnezia, and plain text.
public enum KeyFile {
    private static let kinds: Set<String> = ["conf", "vpn", "wg", "awg", "txt"]
    /// A key is a few kilobytes, a long list of servers a few hundred.
    private static let most = 4 << 20

    public static func isOne(_ url: URL) -> Bool {
        url.isFileURL && kinds.contains(url.pathExtension.lowercased())
    }

    /// What is in it, and the name it gives: a .conf has none of its own but that of the file.
    public static func read(_ url: URL) throws -> (name: String?, key: String) {
        try url.withSecurityScopedAccess {
            guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= most else {
                throw CocoaError(.fileReadTooLarge)
            }
            return try read(Data(contentsOf: url), named: url.deletingPathExtension().lastPathComponent)
        }
    }

    public static func read(_ data: Data, named name: String) throws -> (name: String?, key: String) {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        let isConf = text.range(of: "[Interface]", options: .caseInsensitive) != nil
        return (isConf && !name.isEmpty ? name : nil, text)
    }
}
