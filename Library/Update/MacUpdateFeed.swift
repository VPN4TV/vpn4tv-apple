#if os(macOS)
    import Foundation
    import Libbox

    /// VPN4TV: the newest build of the variant from our site, in place of
    /// upstream's GitHub releases, whose packages are another program. One
    /// file:
    ///   {"version": "5.9.3", "url": "https://….zip", "size": 1, "sha256": "…",
    ///    "page": "https://…", "notes": {"en": "…", "ru": "…"}}
    /// What it names is taken only if it is signed as this app is
    /// (MacUpdateInstaller).
    public enum MacUpdateFeed {
        private static let address = "https://bell.a4e.ar/vpn4tv-mac-update.json"

        private struct Feed: Decodable {
            let version: String
            let url: String
            let mirrors: [String]?
            let size: Int64
            let sha256: String
            let page: String
            let notes: [String: String]?
        }

        /// The build in the feed if it is newer than this one; `force` whatever
        /// its version.
        public static func check(force: Bool = false) async throws -> UpdateInfo? {
            var request = URLRequest(url: URL(string: source)!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            request.setValue("VPN4TV/\(Bundle.main.version) macOS", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            return try read(data, current: Bundle.main.version, force: force, languages: Bundle.main.preferredLocalizations)
        }

        private static var source: String {
            #if DEBUG
                if let other = ProcessInfo.processInfo.environment["VPN4TV_UPDATE_FEED"] { return other }
            #endif
            return address
        }

        /// Apart from the request, for the tests.
        static func read(_ data: Data, current: String, force: Bool = false, languages: [String]) throws -> UpdateInfo? {
            let feed = try JSONDecoder().decode(Feed.self, from: data)
            guard force || isNewer(feed.version, than: current) else { return nil }
            let notes = languages.lazy.compactMap { feed.notes?[$0] }.first ?? feed.notes?["en"]
            return UpdateInfo(versionName: feed.version, releaseURL: feed.page, downloadURL: feed.url, mirrors: feed.mirrors ?? [], releaseNotes: notes, fileSize: feed.size, sha256: feed.sha256.lowercased())
        }

        /// 5.10.0 after 5.9.3; anything but numbers between points is no version.
        static func isNewer(_ version: String, than current: String) -> Bool {
            guard let new = numbers(version), let old = numbers(current) else { return false }
            for index in 0 ..< max(new.count, old.count) {
                let a = index < new.count ? new[index] : 0
                let b = index < old.count ? old[index] : 0
                if a != b { return a > b }
            }
            return false
        }

        private static func numbers(_ version: String) -> [Int]? {
            let parts = version.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            guard !parts.isEmpty, !parts.contains(nil) else { return nil }
            return parts.compactMap(\.self)
        }
    }
#endif
