#if os(macOS)
    import Foundation

    /// VPN4TV: a newer build for the variant from our site (MacUpdateFeed).
    public struct UpdateInfo: Codable, Equatable {
        public let versionName: String
        /// The page that tells about it, for a download by hand.
        public let releaseURL: String
        /// The zipped app, and the same file elsewhere.
        public let downloadURL: String
        public let mirrors: [String]
        public let releaseNotes: String?
        public let fileSize: Int64
        public let sha256: String
    }
#endif
