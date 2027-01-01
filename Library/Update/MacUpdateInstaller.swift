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

        /// `progress` hears how many bytes of `info.fileSize` are here.
        public static func download(_ info: UpdateInfo, progress: @escaping @Sendable (Int64) -> Void) async throws -> URL {
            let sources = ([info.downloadURL] + info.mirrors).compactMap { URL(string: $0) }.filter { $0.scheme == "https" }
            return try await download(from: sources, progress: progress)
        }

        /// From the source that is faster here, and from another when it lets
        /// down. Our server is the faster one in Russia, GitHub far from Europe:
        /// fifteen times in Argentina. What comes is checked the same way
        /// wherever it came from (unpack).
        static func download(from sources: [URL], progress: @escaping @Sendable (Int64) -> Void) async throws -> URL {
            let first = await fastest(of: sources)
            var failure: Error = Failure.damaged
            for source in sources.filter({ $0 == first }) + sources.filter({ $0 != first }) {
                do {
                    return try await fetch(source, progress: progress)
                } catch {
                    if Task.isCancelled { throw error }
                    failure = error
                }
            }
            throw failure
        }

        /// Which gives its first megabyte sooner; nil when none does in time.
        private static func fastest(of sources: [URL]) async -> URL? {
            guard sources.count > 1 else { return sources.first }
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            return await withTaskGroup(of: URL?.self) { group in
                for source in sources {
                    group.addTask {
                        var request = URLRequest(url: source, timeoutInterval: 10)
                        request.setValue("bytes=0-1048575", forHTTPHeaderField: "Range")
                        guard let (data, response) = try? await session.data(for: request), !data.isEmpty,
                              [200, 206].contains((response as? HTTPURLResponse)?.statusCode)
                        else { return nil }
                        return source
                    }
                }
                for await source in group where source != nil {
                    group.cancelAll()
                    return source
                }
                return nil
            }
        }

        static func fetch(_ url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws -> URL {
            let (file, response) = try await URLSession(configuration: .ephemeral).download(from: url, delegate: Progress(report: progress))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let folder = temporaryDirectory.appendingPathComponent("\(temporaryPrefix)\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let archive = folder.appendingPathComponent("VPN4TV.zip")
            try FileManager.default.moveItem(at: file, to: archive)
            return archive
        }

        private static let temporaryPrefix = "VPN4TV-update-"
        private static var temporaryDirectory: URL { FileManager.default.temporaryDirectory }

        /// What an update left behind: the app that did it is gone by then.
        public static func removeLeftovers() {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: temporaryDirectory.path)) ?? []
            for name in names where name.hasPrefix(temporaryPrefix) {
                try? FileManager.default.removeItem(at: temporaryDirectory.appendingPathComponent(name))
            }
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

        /// The task's own count: URLSessionDownloadDelegate's didWriteData does
        /// not come to a delegate of one awaited download, and the bar of the
        /// first update stood at nothing for its minute and a half.
        private final class Progress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
            /// Some hundreds of times for an app, not once for every packet.
            private static let step: Int64 = 256 * 1024
            private let report: @Sendable (Int64) -> Void
            private var observation: NSKeyValueObservation?

            init(report: @escaping @Sendable (Int64) -> Void) {
                self.report = report
            }

            func urlSession(_: URLSession, didCreateTask task: URLSessionTask) {
                var told: Int64 = 0
                observation = task.observe(\.countOfBytesReceived) { [report] task, _ in
                    guard task.countOfBytesReceived - told >= Self.step else { return }
                    told = task.countOfBytesReceived
                    report(told)
                }
            }
        }
    }
#endif
