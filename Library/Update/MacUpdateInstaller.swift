#if os(macOS)
    import CryptoKit
    import Foundation
    import Security

    /// VPN4TV: puts the new build of the variant from our site in the place of
    /// the running one. Upstream ran the downloaded package as root without a
    /// look at who had signed it; here the zipped app is taken only if it is
    /// this very app signed by our team's Developer ID, and replaced without an
    /// administrator's password: who put the app into Applications owns it.
    public enum MacUpdateInstaller {
        public enum Failure: LocalizedError {
            case damaged
            case notOurs
            case cannotReplace(String)

            public var errorDescription: String? {
                switch self {
                case .damaged: String(localized: "The download is damaged. Try again.")
                case .notOurs: String(localized: "The download is not signed by VPN4TV.")
                case let .cannotReplace(why): String(format: String(localized: "Couldn't replace the app: %@"), why)
                }
            }
        }

        public static func download(_ info: UpdateInfo, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
            guard let url = URL(string: info.downloadURL), url.scheme == "https" else { throw Failure.damaged }
            let observer = Progress(size: info.fileSize, report: progress)
            let (file, response) = try await URLSession(configuration: .ephemeral).download(from: url, delegate: observer)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("VPN4TV-update-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let archive = folder.appendingPathComponent("VPN4TV.zip")
            try FileManager.default.moveItem(at: file, to: archive)
            return archive
        }

        /// The app out of the archive, once it has proved to be ours and the one
        /// the feed speaks of.
        public static func unpack(
            _ archive: URL, info: UpdateInfo,
            identifier: String = AppConfiguration.packageName + ".standalone", team: String = AppConfiguration.teamID
        ) throws -> URL {
            guard try digest(of: archive) == info.sha256 else { throw Failure.damaged }
            let folder = archive.deletingLastPathComponent().appendingPathComponent("new", isDirectory: true)
            try run("/usr/bin/ditto", ["-x", "-k", archive.path, folder.path])
            let apps = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "app" }
            guard apps.count == 1, let app = apps.first else { throw Failure.damaged }
            try verify(app, identifier: identifier, team: team)
            guard Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == info.versionName else { throw Failure.damaged }
            try? FileManager.default.removeItem(at: archive)
            return app
        }

        /// The app's identifier, Apple's chain and our team, nested code
        /// included, and nothing changed since it was signed.
        static func verify(_ app: URL, identifier: String, team: String) throws {
            let text = "identifier \"\(identifier)\" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists "
                + "and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"\(team)\""
            var code: SecStaticCode?
            var requirement: SecRequirement?
            let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
            guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
                  SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement,
                  SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
            else { throw Failure.notOurs }
        }

        /// The new app in the place of the old one, as it came: the marks the
        /// browser left on the old one are not carried over.
        public static func replace(_ old: URL = Bundle.main.bundleURL, with app: URL) throws {
            do {
                _ = try FileManager.default.replaceItemAt(old, withItemAt: app, options: .usingNewMetadataOnly)
            } catch {
                throw Failure.cannotReplace(error.localizedDescription)
            }
        }

        /// Opens the new app once this one has gone.
        public static func openWhenGone() throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.5; done; exec /usr/bin/open \"$2\"", "sh",
                                 String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundleURL.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
        }

        private static func digest(of file: URL) throws -> String {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var hash = SHA256()
            while let part = try handle.read(upToCount: 1 << 20), !part.isEmpty {
                hash.update(data: part)
            }
            return hash.finalize().map { String(format: "%02x", $0) }.joined()
        }

        private static func run(_ tool: String, _ arguments: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw Failure.damaged }
        }

        private final class Progress: NSObject, URLSessionDownloadDelegate {
            private let size: Int64
            private let report: @Sendable (Double) -> Void

            init(size: Int64, report: @escaping @Sendable (Double) -> Void) {
                self.size = size
                self.report = report
            }

            func urlSession(_: URLSession, downloadTask _: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten written: Int64, totalBytesExpectedToWrite expected: Int64) {
                let total = expected > 0 ? expected : size
                if total > 0 { report(min(1, Double(written) / Double(total))) }
            }

            func urlSession(_: URLSession, downloadTask _: URLSessionDownloadTask, didFinishDownloadingTo _: URL) {}
        }
    }
#endif
