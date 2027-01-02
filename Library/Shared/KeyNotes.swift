import Foundation

/// VPN4TV: the last key downloads that did not go straight through (InfraAnchor.fetch), for Send to support: who failed,
/// how, and whether the key came at last. Without the links' paths and without addresses: a key's link holds its secret.
/// The same words again, as from a device that is offline for hours, are counted, not repeated. In the App Group's
/// defaults: the refreshes in the background have a process of their own. As the last key lines of our desktop programs.
public enum KeyNotes {
    struct Note: Codable, Equatable {
        var text: String
        var first: Date
        var last: Date
        var times: Int
    }

    private static let key = "vpn4tv.key.notes"
    static let most = 6
    private static let lock = NSLock()

    static var store: UserDefaults { UserDefaults(suiteName: FilePath.groupName) ?? .standard }

    public static func write(_ text: String) { write(text, to: store, now: Date()) }

    static func write(_ text: String, to store: UserDefaults, now: Date) {
        lock.lock()
        defer { lock.unlock() }
        var notes = read(store)
        if let known = notes.firstIndex(where: { $0.text == text }) {
            notes[known].last = now
            notes[known].times += 1
        } else {
            notes.append(Note(text: text, first: now, last: now, times: 1))
        }
        store.set(try? JSONEncoder().encode(Array(notes.suffix(most))), forKey: key)
    }

    static func read(_ store: UserDefaults) -> [Note] {
        store.data(forKey: key).flatMap { try? JSONDecoder().decode([Note].self, from: $0) } ?? []
    }

    /// For the report; empty when every key came straight from its link.
    static func lines(_ store: UserDefaults) -> [String] {
        let notes = read(store)
        guard !notes.isEmpty else { return [] }
        return ["the last key downloads that did not go straight through, UTC:"] + notes.map { note in
            "  \(ReportState.clock(note.first)) \(note.text)" + (note.times > 1 ? " (\(note.times) times, the last at \(ReportState.clock(note.last)))" : "")
        }
    }
}
