#if os(macOS)
    import CrashReporter
    @testable import Library
    import XCTest

    /// VPN4TV: what the system extension of our site's variant keeps of its
    /// sessions and crashes. Its files are out of the app's reach, so it sends
    /// them by itself from its own home: until 59303 they stayed there unsent.
    final class SystemExtensionReportsTests: XCTestCase {
        private typealias Sent = (body: String, kind: String, report: String, bridges: String?)

        private let bundle = "com.vpn4tv.client.macOSExtension"
        private var home: URL!
        private var sent: [Sent] = []
        private let choices = "vpn4tv.tests.\(UUID().uuidString)"
        private let usual = FilePath.groupDefaults

        override func setUpWithError() throws {
            home = FileManager.default.temporaryDirectory.appendingPathComponent("extension-home-\(UUID().uuidString)", isDirectory: true)
            FilePath.systemExtensionHome = home
            let defaults = UserDefaults(suiteName: choices)
            FilePath.groupDefaults = { defaults }
            try FileManager.default.createDirectory(at: FilePath.workingDirectory, withIntermediateDirectories: true)
            sent = []
        }

        override func tearDownWithError() throws {
            FilePath.systemExtensionHome = nil
            FilePath.groupDefaults = usual
            UserDefaults().removePersistentDomain(forName: choices)
            try? FileManager.default.removeItem(at: home)
        }

        private func upload(taken: Bool = true) {
            ReportUploader.uploadPending { body, kind, report, bridges in
                self.sent.append((body, kind, report, bridges))
                return taken
            }
        }

        private func names(_ folder: String = "") throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: FilePath.workingDirectory.appendingPathComponent(folder).path).sorted()
        }

        /// The folders ExtensionProvider gives the core and PLCrashReporter.
        func testReportsAreLookedForWhereTheExtensionWritesThem() {
            XCTAssertEqual(FilePath.workingDirectory.path, home.path + "/Working")
            XCTAssertEqual(CrashReportArchive.crashReportsDirectory.path, home.path + "/Working/crash_reports")
            XCTAssertEqual(OOMReportArchive.reportsDirectory.path, home.path + "/Working/oom_reports")
            XCTAssertEqual(CrashReportArchive.pendingNativeCrashBaseDirectory.path, home.path + "/NativeCrash")
        }

        /// The process lives on between sessions: one that ended in order
        /// leaves nothing, one cut off is told once by the next process.
        func testASessionCutOffIsReportedOnce() throws {
            let first = SessionMarker()
            first.begin(directory: FilePath.workingDirectory, bridges: "xray=Y") { _, _ in }
            first.end()
            first.begin(directory: FilePath.workingDirectory, bridges: "xray=N") { _, _ in }
            first.setPhase("running")
            upload()
            XCTAssertTrue(sent.isEmpty, "the session under way is no report: \(sent.map(\.kind))")

            // The next process after a crash or a kill.
            let second = SessionMarker()
            second.begin(directory: FilePath.workingDirectory, bridges: "") { _, _ in }
            upload(taken: false)
            upload()
            upload()
            XCTAssertEqual(sent.map(\.kind), ["exit-unclean", "exit-unclean"], "once more after a receiver that was down, then no more")
            let last = try XCTUnwrap(sent.last)
            XCTAssertEqual(last.bridges, "xray=N")
            XCTAssertTrue(last.body.contains(#""phase":"running""#), last.body)
            XCTAssertTrue(last.body.contains(#""process":"extension""#), last.body)
            XCTAssertEqual(EndNotice.pending(), .system, "and Home says that the VPN turned off")
            second.end()
            first.end()
        }

        /// Settings › Data and privacy: nothing goes while the switch is off,
        /// nothing is lost either, and what has waited goes once it is on.
        func testNothingGoesWhileTheReportsAreTurnedOff() {
            let first = SessionMarker()
            first.begin(directory: FilePath.workingDirectory, bridges: "") { _, _ in }
            let next = SessionMarker()
            next.begin(directory: FilePath.workingDirectory, bridges: "") { _, _ in }

            XCTAssertTrue(ReportUploader.automaticUploadsEnabled, "on until the person says otherwise")
            ReportUploader.automaticUploadsEnabled = false
            upload()
            XCTAssertTrue(sent.isEmpty, "\(sent.map(\.kind))")
            ReportUploader.automaticUploadsEnabled = true
            upload()
            upload()
            XCTAssertEqual(sent.map(\.kind), ["exit-unclean"])
            next.end()
            first.end()
        }

        /// As the core leaves its crash at the next start (libbox/log.go).
        func testAGoCrashGoesOnceAndExplainsTheSession() throws {
            let marker = SessionMarker()
            marker.begin(directory: FilePath.workingDirectory, bridges: "xray=Y") { _, _ in }
            let name = ReportArchive.timestampFormatter.string(from: Date())
            let report = CrashReportArchive.crashReportsDirectory.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: report, withIntermediateDirectories: true)
            try Data("panic: boom\n\ngoroutine 1 [running]:\n".utf8).write(to: report.appendingPathComponent("go.log"))
            try Data(#"{"source":"NetworkExtension","coreVersion":"1.14"}"#.utf8).write(to: report.appendingPathComponent("metadata.json"))
            try Data(#"{"outbounds":[{"password":"secret"}]}"#.utf8).write(to: report.appendingPathComponent("configuration.json"))

            let next = SessionMarker()
            next.begin(directory: FilePath.workingDirectory, bridges: "") { _, _ in }
            upload()
            upload()
            XCTAssertEqual(sent.map(\.kind), ["crash"], "the crash explains the session that was cut off")
            let body = try XCTUnwrap(sent.first).body
            XCTAssertTrue(body.contains("panic: boom"), body)
            XCTAssertFalse(body.contains("secret"), "the configuration stays on the Mac")
            XCTAssertEqual(try names().filter { $0.hasPrefix("session-unclean") }, [])
            next.end()
            marker.end()
        }

        /// PLCrashReporter's pending report, of this very process's threads.
        func testANativeCrashIsTakenFromTheExtensionsHome() throws {
            let reporter = try XCTUnwrap(PLCrashReporter(configuration: PLCrashReporterConfig(signalHandlerType: .BSD, symbolicationStrategy: [])))
            let pending = CrashReportArchive.pendingNativeCrashReportURL(bundleIdentifier: bundle)
            try FileManager.default.createDirectory(at: pending.deletingLastPathComponent(), withIntermediateDirectories: true)
            try reporter.generateLiveReportAndReturnError().write(to: pending)

            CrashReportManager.archivePendingExtensionReports(of: [bundle])
            XCTAssertFalse(FileManager.default.fileExists(atPath: pending.path))
            upload()
            upload()
            XCTAssertEqual(sent.map(\.kind), ["crash-native"])
            XCTAssertTrue(try XCTUnwrap(sent.first).body.contains("Binary Images"))
        }

        /// Send to support has the same text whether the app read the previous
        /// session from the storage or the extension gave it with its answer.
        func testThePreviousSessionComesWithTheExtensionsAnswer() {
            let state = ["xray: 17:39:30 [Warning] slow", "bridges: 42880 listens"]
            let previous = ["session began: 01-01 16:09:28", "— ended: the VPN was off. —"]
            let answer = SupportState.decode(SupportState.encode(state + SupportState.previousSession(previous)))
            XCTAssertEqual(
                ReportUploader.appText(state: answer, previousSession: [], hwid: nil),
                ReportUploader.appText(state: state, previousSession: previous, hwid: nil)
            )
            XCTAssertEqual(SupportState.previousSession([]), [])
        }

        /// What runs, for the app's self-checks: the extension's answer.
        func testTheAppIsToldWhatRuns() throws {
            let runtime = RussiaDirectRuntime()
            XCTAssertNil(runtime.publishedState)
            runtime.configure(basePath: home.path) { _ in nil }
            XCTAssertFalse(RussiaDirectDnsCheck.flag("usesFakeIp", in: runtime.publishedState))
            runtime.publish(.init(content: "{}", state: "on", warn: false), usesFakeIp: true)
            XCTAssertTrue(RussiaDirectDnsCheck.flag("usesFakeIp", in: runtime.publishedState))
            XCTAssertFalse(RussiaDirectDnsCheck.flag("usesDnsRu", in: runtime.publishedState))
            // An earlier build's extension answers it does not read this.
            XCTAssertFalse(RussiaDirectDnsCheck.flag("usesFakeIp", in: Data("The data couldn’t be read.".utf8)))
        }
    }
#endif
