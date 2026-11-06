@testable import Library
import XCTest

// VPN4TV: Android's SavedConfigUpgradeTest where Apple has the same code: a
// saved config upgraded on disk with its xray sidecar, a second run finding it
// in shape, a missing file left alone, and ConfigGenerator.fileLock taken by
// both writers (SavedConfigUpgrade.upgradeFile and ConfigGenerator.writeAll), so
// a subscription refresh cannot be overwritten by the upgrade of the file it
// replaced.
final class SavedConfigUpgradeTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SavedConfigUpgradeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func read(_ path: String) -> String? {
        try? String(contentsOfFile: path, encoding: .utf8)
    }

    /// xray-only as an older build saved it, with its sidecar.
    private func savedXrayOnly() throws -> String {
        let path = directory.appendingPathComponent("config_1.json").path
        try XCTUnwrap(Fixtures.upgrade("xray-only.json")).write(toFile: path, atomically: true, encoding: .utf8)
        try XCTUnwrap(Fixtures.upgrade("xray-only.json.xray.json"))
            .write(toFile: ConfigGenerator.xraySidecarPath(path), atomically: true, encoding: .utf8)
        return path
    }

    func testAnOldConfigIsUpgradedOnDiskWithItsSidecar() throws {
        let path = try savedXrayOnly()
        let sidecar = ConfigGenerator.xraySidecarPath(path)
        let expected = ConfigUpgrade.upgrade(try XCTUnwrap(read(path)), ConfigUpgrade.Sidecars(xray: read(sidecar)))
        XCTAssertFalse(expected.changes.isEmpty)

        let changes = try SavedConfigUpgrade.upgradeFile(configPath: path, name: "xray-only")
        XCTAssertEqual(changes, expected.changes)
        XCTAssertEqual(read(path), expected.json)
        XCTAssertEqual(read(sidecar), expected.xray)

        // Upgraded once: the next run finds it in shape and writes nothing.
        let after = read(path)
        XCTAssertEqual(try SavedConfigUpgrade.upgradeFile(configPath: path, name: "xray-only"), [])
        XCTAssertEqual(read(path), after)
    }

    func testAMissingFileIsLeftAlone() throws {
        let path = directory.appendingPathComponent("config_9.json").path
        XCTAssertEqual(try SavedConfigUpgrade.upgradeFile(configPath: path, name: "gone"), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    /// `write` runs on another thread while the test holds the lock: it must not
    /// finish before the lock is released, and must finish after.
    private func assertWaitsForTheLock(_ write: @escaping @Sendable () -> Void, file: StaticString = #filePath, line: UInt = #line) {
        let finished = DispatchSemaphore(value: 0)
        ConfigGenerator.fileLock.lock()
        DispatchQueue.global().async {
            write()
            finished.signal()
        }
        XCTAssertEqual(finished.wait(timeout: .now() + 0.3), .timedOut, "wrote while the lock was held", file: file, line: line)
        ConfigGenerator.fileLock.unlock()
        XCTAssertEqual(finished.wait(timeout: .now() + 5), .success, "never wrote after the lock was released", file: file, line: line)
    }

    func testWriteAllTakesTheLock() throws {
        let path = directory.appendingPathComponent("config_2.json").path
        let generated = GeneratedConfig(singbox: "{}", xrayJSON: nil, outlineJSON: nil, wireproxyJSON: nil)
        assertWaitsForTheLock { try? ConfigGenerator.writeAll(configPath: path, generated) }
        XCTAssertEqual(read(path), "{}")
    }

    func testTheUpgradeTakesTheLock() throws {
        let path = try savedXrayOnly()
        let before = read(path)
        assertWaitsForTheLock { _ = try? SavedConfigUpgrade.upgradeFile(configPath: path, name: "xray-only") }
        XCTAssertNotEqual(read(path), before)
    }

    /// A refresh that comes while an upgrade waits for the file keeps its
    /// config, whichever goes first. That the two never interleave is what the
    /// two tests above check (this one passes without writeAll's lock too).
    func testARefreshDuringAnUpgradeIsKept() throws {
        let path = try savedXrayOnly()
        let fresh = GeneratedConfig(singbox: "{\"refreshed\":true}", xrayJSON: nil, outlineJSON: nil, wireproxyJSON: nil)
        let upgraded = DispatchSemaphore(value: 0)
        ConfigGenerator.fileLock.lock()
        DispatchQueue.global().async {
            _ = try? SavedConfigUpgrade.upgradeFile(configPath: path, name: "xray-only")
            upgraded.signal()
        }
        let refreshed = DispatchSemaphore(value: 0)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) {
            try? ConfigGenerator.writeAll(configPath: path, fresh)
            refreshed.signal()
        }
        Thread.sleep(forTimeInterval: 0.3)
        ConfigGenerator.fileLock.unlock()
        XCTAssertEqual(upgraded.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(refreshed.wait(timeout: .now() + 5), .success)
        // Whichever got the lock first, the refresh is what stays: either it
        // wrote after the upgrade, or the upgrade found "{\"refreshed\":true}"
        // (not one of ours) and left it alone.
        XCTAssertEqual(read(path), fresh.singbox)
    }
}
