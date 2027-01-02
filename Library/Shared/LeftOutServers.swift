import Foundation

/// VPN4TV: the servers of a key that were left out because of an error in them (OutboundSkip), for a word about it on Home:
/// fewer servers than one expected, and why was only in the log. The person is told once; a server that is left out at
/// every refresh is no news, one that came back and fails again is.
public enum LeftOutServers {
    private struct Note: Codable, Equatable {
        var servers: [String]
        var told = false
    }

    private static let key = "vpn4tv.leftOut"
    private static var store: UserDefaults { FilePath.groupDefaults() ?? .standard }

    private static func read() -> [String: Note] {
        store.data(forKey: key).flatMap { try? JSONDecoder().decode([String: Note].self, from: $0) } ?? [:]
    }

    private static func change(_ edit: (inout [String: Note]) -> Void) {
        let before = read()
        var notes = before
        edit(&notes)
        if notes != before { store.set(try? JSONEncoder().encode(notes), forKey: key) }
    }

    /// After a key was added or refreshed: those left out of it this time, none most often.
    static func note(_ servers: [String], profileID: Int64) {
        change { notes in
            if servers.isEmpty {
                notes["\(profileID)"] = nil
            } else if notes["\(profileID)"].map({ Set($0.servers) }) != Set(servers) {
                notes["\(profileID)"] = Note(servers: servers)
            }
        }
    }

    /// What the person has not been told yet.
    public static func untold(profileID: Int64) -> [String] {
        read()["\(profileID)"].map { $0.told ? [] : $0.servers } ?? []
    }

    public static func told(profileID: Int64) {
        change { $0["\(profileID)"]?.told = true }
    }
}
