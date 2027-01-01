@testable import Library
import Network
import XCTest

/// VPN4TV: the updates of the Mac variant from our site: which version counts
/// as newer, and what is read from the feed.
final class MacUpdateFeedTests: XCTestCase {
    private func feed(_ version: String, notes: String = #""notes": {"en": "Faster", "ru": "Быстрее"},"#) -> Data {
        Data(#"{"version": "\#(version)", \#(notes) "url": "https://example.com/VPN4TV.zip", "size": 12, "sha256": "ABCD", "page": "https://example.com"}"#.utf8)
    }

    func testVersionsAreComparedByNumbers() {
        XCTAssertTrue(MacUpdateFeed.isNewer("5.10.0", than: "5.9.3"))
        XCTAssertTrue(MacUpdateFeed.isNewer("6", than: "5.9.3"))
        XCTAssertTrue(MacUpdateFeed.isNewer("5.9.3.1", than: "5.9.3"))
        XCTAssertFalse(MacUpdateFeed.isNewer("5.9.3", than: "5.9.3"))
        XCTAssertFalse(MacUpdateFeed.isNewer("5.9", than: "5.9.0"))
        XCTAssertFalse(MacUpdateFeed.isNewer("5.9.2", than: "5.9.3"))
        // No version at all: never an update.
        XCTAssertFalse(MacUpdateFeed.isNewer("", than: "5.9.3"))
        XCTAssertFalse(MacUpdateFeed.isNewer("6.0-beta", than: "5.9.3"))
        XCTAssertFalse(MacUpdateFeed.isNewer("..", than: "5.9.3"))
    }

    func testOnlyANewerVersionIsOffered() throws {
        XCTAssertNil(try MacUpdateFeed.read(feed("5.9.3"), current: "5.9.3", languages: ["ru"]))
        XCTAssertNil(try MacUpdateFeed.read(feed("5.9.2"), current: "5.9.3", languages: ["ru"]))
        let info = try XCTUnwrap(MacUpdateFeed.read(feed("5.9.4"), current: "5.9.3", languages: ["ru"]))
        XCTAssertEqual(info.versionName, "5.9.4")
        XCTAssertEqual(info.fileSize, 12)
        XCTAssertEqual(info.sha256, "abcd")
        XCTAssertNotNil(try MacUpdateFeed.read(feed("5.9.3"), current: "5.9.3", force: true, languages: ["ru"]))
    }

    func testNotesInTheLanguageOfTheAppElseInEnglish() throws {
        XCTAssertEqual(try MacUpdateFeed.read(feed("6.0.0"), current: "5.9.3", languages: ["ru"])?.releaseNotes, "Быстрее")
        XCTAssertEqual(try MacUpdateFeed.read(feed("6.0.0"), current: "5.9.3", languages: ["fa"])?.releaseNotes, "Faster")
        XCTAssertNil(try MacUpdateFeed.read(feed("6.0.0", notes: ""), current: "5.9.3", languages: ["ru"])?.releaseNotes)
    }

    func testABrokenFeedIsAFailureNotAnUpdate() {
        XCTAssertThrowsError(try MacUpdateFeed.read(Data("<html>".utf8), current: "5.9.3", languages: ["ru"]))
        XCTAssertThrowsError(try MacUpdateFeed.read(Data(#"{"version": "6.0.0"}"#.utf8), current: "5.9.3", languages: ["ru"]))
    }

    /// What is not our app signed by our Developer ID is refused: an app of
    /// Apple's own under its real identifier, and a folder that is no app.
    func testOnlyOurSignatureIsTaken() {
        XCTAssertThrowsError(try MacUpdateInstaller.verify(URL(fileURLWithPath: "/System/Applications/Calculator.app"), identifier: "com.apple.calculator", team: "M2U4H9KLPY"))
        XCTAssertThrowsError(try MacUpdateInstaller.verify(URL(fileURLWithPath: "/usr"), identifier: "com.vpn4tv.client.standalone", team: "M2U4H9KLPY"))
    }

    /// The bar of the download moves: in the first update it heard nothing and
    /// stood still to the end.
    func testTheDownloadTellsHowFarItIs() async throws {
        let size = 3 << 20
        let server = try PartsServer(part: Data(repeating: 7, count: size / 6), count: 6)
        defer { server.stop() }
        let told = Told()
        let address = try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.start())/VPN4TV.zip"))
        let file = try await MacUpdateInstaller.fetch(address) { told.add($0) }
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        XCTAssertEqual(try Data(contentsOf: file).count, size)
        XCTAssertGreaterThanOrEqual(told.values.count, 3, "told \(told.values)")
        XCTAssertEqual(told.values, told.values.sorted())
        XCTAssertGreaterThan(try XCTUnwrap(told.values.last), Int64(size / 2))
    }

    /// Of two sources the faster one is taken, and the other when it fails.
    func testTheFasterSourceIsTakenAndTheOtherWhenItFails() async throws {
        let slow = try PartsServer(part: Data(repeating: 1, count: 1 << 19), count: 4, pause: 0.6)
        let fast = try PartsServer(part: Data(repeating: 2, count: 1 << 19), count: 4, pause: 0.02)
        let broken = try PartsServer(part: Data(repeating: 3, count: 1 << 19), count: 4, pause: 0.01, whole: false)
        defer { [slow, fast, broken].forEach { $0.stop() } }
        func address(_ server: PartsServer) throws -> URL { try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.start())/VPN4TV.zip")) }
        func first(_ file: URL) throws -> UInt8? {
            defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            return try Data(contentsOf: file).first
        }
        let (slowly, quickly, breaking) = try (address(slow), address(fast), address(broken))
        let taken = try await MacUpdateInstaller.download(from: [slowly, quickly]) { _ in }
        XCTAssertEqual(try first(taken), 2)
        // Quick to begin with, and gone in the middle of the download.
        let saved = try await MacUpdateInstaller.download(from: [breaking, slowly]) { _ in }
        XCTAssertEqual(try first(saved), 1)
        let dead = try XCTUnwrap(URL(string: "http://127.0.0.1:9/VPN4TV.zip"))
        let other = try await MacUpdateInstaller.download(from: [dead, quickly]) { _ in }
        XCTAssertEqual(try first(other), 2)
        do {
            _ = try await MacUpdateInstaller.download(from: [dead]) { _ in }
            XCTFail("nothing to download from")
        } catch {}
    }

    /// The whole way of an update on a build of ours (dmg.sh): out of the
    /// archive, past the checks, into the place of an older app. Only where the
    /// build is: TEST_RUNNER_VPN4TV_UPDATE_DIR=<its folder>.
    func testABuildOfOursReplacesAnOlderApp() throws {
        guard let build = ProcessInfo.processInfo.environment["VPN4TV_UPDATE_DIR"] else {
            throw XCTSkip("no build to take")
        }
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("update-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: folder.appendingPathComponent("Applications"), withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let feed = try Data(contentsOf: URL(fileURLWithPath: build + "/vpn4tv-mac-update.json"))
        let info = try XCTUnwrap(MacUpdateFeed.read(feed, current: "1.0", languages: ["ru"]))
        func unpack(_ name: String) throws -> URL {
            let archive = folder.appendingPathComponent(name).appendingPathComponent("VPN4TV.zip")
            try files.createDirectory(at: archive.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.copyItem(at: URL(fileURLWithPath: build + "/VPN4TV.zip"), to: archive)
            let app = try MacUpdateInstaller.unpack(archive, info: info, identifier: "com.vpn4tv.client.standalone", team: "M2U4H9KLPY")
            XCTAssertFalse(files.fileExists(atPath: archive.path), "the archive is not left behind")
            return app
        }

        let installed = folder.appendingPathComponent("Applications/VPN4TV.app")
        try files.createDirectory(at: installed.appendingPathComponent("Contents/old"), withIntermediateDirectories: true)
        try MacUpdateInstaller.replace(installed, with: unpack("first"))
        XCTAssertFalse(files.fileExists(atPath: installed.path + "/Contents/old"))
        XCTAssertEqual(NSDictionary(contentsOfFile: installed.path + "/Contents/Info.plist")?["CFBundleShortVersionString"] as? String, info.versionName)
        XCTAssertNoThrow(try MacUpdateInstaller.verify(installed, identifier: "com.vpn4tv.client.standalone", team: "M2U4H9KLPY"))

        // The same app under another team, another name, or touched by someone.
        XCTAssertThrowsError(try MacUpdateInstaller.verify(installed, identifier: "com.vpn4tv.client.standalone", team: "AAAAAAAAAA"))
        XCTAssertThrowsError(try MacUpdateInstaller.verify(installed, identifier: "com.vpn4tv.client", team: "M2U4H9KLPY"))
        try Data("x".utf8).write(to: installed.appendingPathComponent("Contents/Resources/added.txt"))
        XCTAssertThrowsError(try MacUpdateInstaller.verify(installed, identifier: "com.vpn4tv.client.standalone", team: "M2U4H9KLPY"))
    }
}

private final class Told: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: [Int64] = []

    var values: [Int64] {
        lock.withLock { bytes }
    }

    func add(_ value: Int64) {
        lock.withLock { bytes.append(value) }
    }
}

/// A file over HTTP in parts a little apart, or the piece of it asked for.
/// `whole` false: the first megabyte on its own is given, the whole file breaks
/// off in the middle.
private final class PartsServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "parts-server")
    private let part: Data
    private let count: Int
    private let pause: Double
    private let whole: Bool

    init(part: Data, count: Int, pause: Double = 0.1, whole: Bool = true) throws {
        self.part = part
        self.count = count
        self.pause = pause
        self.whole = whole
        listener = try NWListener(using: .tcp, on: .any)
    }

    func start() -> UInt16 {
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [self] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, _, _ in
                let piece = String(decoding: data ?? Data(), as: UTF8.self).contains("Range: bytes=0-1048575")
                let parts = piece ? max(1, (1 << 20) / part.count) : count
                let head = "HTTP/1.1 \(piece ? "206 Partial Content" : "200 OK")\r\nContent-Type: application/zip\r\n"
                    + "Content-Length: \(part.count * parts)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
                for index in 0 ..< parts {
                    queue.asyncAfter(deadline: .now() + pause * Double(index + 1)) { [self] in
                        if !whole, !piece, index == parts / 2 {
                            connection.forceCancel()
                        } else {
                            connection.send(content: part, completion: .contentProcessed { _ in })
                        }
                    }
                }
            }
        }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
        return listener.port?.rawValue ?? 0
    }

    func stop() {
        listener.cancel()
    }
}
