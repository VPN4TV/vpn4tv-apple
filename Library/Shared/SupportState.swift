import Foundation

/// VPN4TV: what Send to support asks the running extension for, since the
/// core, its bridges and xray live there and the app only sends the report:
/// the xray bridge's own warnings and errors ("xray: …", names and addresses
/// taken out) and a check of the bridges' ports ("bridges: …", BridgeCheck).
/// Android puts the same lines into app.txt (SupportReport.state, 5.7.0).
public enum SupportState {
    /// The app's message for it. Not a property list, so never taken for
    /// reload options (ExtensionStartOptions): handleAppMessage looks for it first.
    public static let request = Data("vpn4tv:support-state".utf8)
    /// How long the app waits for the answer: the port check takes 1.5 s at most.
    static let answerWait: TimeInterval = 5

    /// Extension: the lines, xray's first.
    static func lines(bridgePorts: [Int], base: Int, xray: String) -> [String] {
        var lines = xrayLines(xray)
        if let bridges = BridgeCheck.reportLine(bridgePorts, base: base) {
            lines.append(bridges)
        }
        return lines
    }

    /// Extension: the previous session (RunJournal) as app.txt has it, for an
    /// app that cannot read it from the storage.
    static func previousSession(_ lines: [String]) -> [String] {
        lines.isEmpty ? [] : [RunJournal.header] + lines
    }

    // Names and addresses as Android's SupportReport takes them out; the
    // bridges' own loopback addresses stay.
    private static let name = try! NSRegularExpression(pattern: #"\b(?:[A-Za-z0-9-]+\.)+[A-Za-z]{2,}\b"#)
    private static let address4 = try! NSRegularExpression(pattern: #"\b(?!127\.)(?:\d{1,3}\.){3}\d{1,3}\b"#)
    private static let address6 = try! NSRegularExpression(pattern: #"\[[0-9A-Fa-f]*:[0-9A-Fa-f:.%]*\]"#)

    /// Xray's lines ("17:39:30 [Warning] …", XrayProblems) for a report or the
    /// journal: "xray: …", names and addresses other than loopback taken out.
    static func xrayLines(_ text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: true).compactMap { raw in
            let line = String(raw)
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            var clean = name.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "<name>")
            clean = address6.stringByReplacingMatches(in: clean, range: NSRange(clean.startIndex..., in: clean), withTemplate: "[<address>]")
            clean = address4.stringByReplacingMatches(in: clean, range: NSRange(clean.startIndex..., in: clean), withTemplate: "<address>")
            return "xray: " + clean
        }
    }

    static func encode(_ lines: [String]) -> Data {
        Data(lines.joined(separator: "\n").utf8)
    }

    static func decode(_ data: Data?) -> [String] {
        guard let data, let text = String(data: data, encoding: .utf8) else { return [] }
        return text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }
}
