@testable import Library
import Foundation
import XCTest

/// A refreshed subscription that lists the same servers in another order
/// leaves a running tunnel alone (ServersOrder): our server ranks the keys of
/// long subscriptions every few hours, and a reload for it dropped every
/// connection (2026-12-12). Anything else is written and reported as before.
/// Port of SubscriptionStoreTest.kt; keys and hosts below are made up.
final class ServersOrderTests: XCTestCase {
    private var savedDns: SubscriptionDns!
    private var folder: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        savedDns = ProxyParser.lastDns
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("servers-order-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        ProxyParser.lastDns = savedDns
        try? FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    private var path: String { folder.appendingPathComponent("1.json").path }

    private func native(_ tag: String, password: String = "secret") -> ProxyConfig {
        ProxyConfig(tag: tag, type: "shadowsocks", server: "192.0.2.30", serverPort: 8388,
                    outbound: ["type": "shadowsocks", "tag": tag, "server": "192.0.2.30", "server_port": 8388,
                               "method": "aes-256-gcm", "password": password])
    }

    private func trustTunnel(_ tag: String, key: String = "AAEB") -> ProxyConfig {
        ProxyConfig(tag: tag, type: "trusttunnel", server: "", serverPort: 0, outbound: [:], ttUrl: "tt://?\(key)")
    }

    /// Servers sing-box runs itself and every bridge whose port follows its
    /// place in the subscription.
    private var servers: [ProxyConfig] {
        [
            native("EE1"), TestProxies.outline("OL1"), native("AL2"), TestProxies.xray("XH1"), trustTunnel("US10T"),
            TestProxies.awg("AWG1"), TestProxies.outline("OL2"), TestProxies.xray("XH2"), trustTunnel("DE11T", key: "AAEC"),
        ]
    }

    private func order(_ all: [ProxyConfig], _ places: [Int]) -> [ProxyConfig] {
        places.map { all[$0] }
    }

    @discardableResult
    private func store(_ proxies: [ProxyConfig], running: Bool) throws -> ServersOrder.Stored {
        try ServersOrder.store(
            ConfigGenerator.generateFull(proxies), servers: ServersOrder.serversMark(proxies), configPath: path, running: running
        )
    }

    /// The config and its sidecars as they are on the storage, without the record.
    private func files() throws -> [String: String] {
        var all: [String: String] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where !name.hasSuffix(".servers") {
            all[name] = try String(contentsOfFile: folder.appendingPathComponent(name).path, encoding: .utf8)
        }
        return all
    }

    private func tags() throws -> [String] {
        let known = Set(servers.map(\.tag))
        return jsonObject(try String(contentsOfFile: path, encoding: .utf8)).objects("outbounds")
            .compactMap { $0["tag"] as? String }.filter(known.contains)
    }

    func testTheMarkOfServersDoesNotDependOnTheirOrder() throws {
        let listed = try ServersOrder.serversMark(servers)
        XCTAssertEqual(try ServersOrder.serversMark(servers.reversed()), listed)
        XCTAssertEqual(try ServersOrder.serversMark(order(servers, [4, 0, 8, 2, 6, 1, 7, 3, 5])), listed)
    }

    func testTheMarkOfServersFollowsTheServers() throws {
        let listed = try ServersOrder.serversMark(servers)
        XCTAssertNotEqual(try ServersOrder.serversMark(Array(servers.dropLast())), listed, "a server removed")
        XCTAssertNotEqual(try ServersOrder.serversMark(servers + [native("SG10")]), listed, "a server added")
        var changed = servers
        changed[0] = native("EE1", password: "other")
        XCTAssertNotEqual(try ServersOrder.serversMark(changed), listed, "other settings under the same name")
        changed = servers
        changed[4] = trustTunnel("US10T", key: "AAED")
        XCTAssertNotEqual(try ServersOrder.serversMark(changed), listed, "another bridge key")
    }

    func testTheFilesThemselvesFollowTheOrder() throws {
        let first = try ConfigGenerator.generateFull(servers)
        let second = try ConfigGenerator.generateFull(servers.reversed())
        XCTAssertNotEqual(first.singbox, second.singbox)
        // The bridges' ports follow the order of the keys. (The two Outline
        // keys of the fixture are one link, so their sidecar is the same.)
        XCTAssertNotEqual(first.ttJSON, second.ttJSON)
    }

    func testAnotherOrderOfTheSameServersLeavesARunningTunnelAlone() throws {
        try store(servers, running: false)
        let before = try files()

        let stored = try store(servers.reversed(), running: true)

        XCTAssertEqual(stored, ServersOrder.Stored(changed: false, reordered: true))
        XCTAssertEqual(try files(), before)
    }

    func testAnotherOrderIsWrittenWhenTheTunnelIsDown() throws {
        try store(servers, running: false)
        let before = try files()

        let stored = try store(servers.reversed(), running: false)

        XCTAssertEqual(stored, ServersOrder.Stored(changed: true, reordered: false))
        XCTAssertNotEqual(try files(), before)
        XCTAssertEqual(try tags(), servers.reversed().map(\.tag))
    }

    func testTheOrderKeptForARunningTunnelIsWrittenByTheNextRefreshThatFindsItDown() throws {
        try store(servers, running: false)
        XCTAssertTrue(try store(servers.reversed(), running: true).reordered)
        XCTAssertEqual(try tags(), servers.map(\.tag))

        XCTAssertTrue(try store(servers.reversed(), running: false).changed)
        XCTAssertEqual(try tags(), servers.reversed().map(\.tag))
    }

    func testOrderAfterOrderKeepsARunningTunnel() throws {
        try store(servers, running: false)
        let before = try files()

        XCTAssertTrue(try store(servers.reversed(), running: true).reordered)
        XCTAssertTrue(try store(order(servers, [4, 0, 8, 2, 6, 1, 7, 3, 5]), running: true).reordered)
        // Back to the order on the storage: nothing to tell apart.
        XCTAssertEqual(try store(servers, running: true), ServersOrder.Stored(changed: false, reordered: false))
        XCTAssertEqual(try files(), before)
    }

    func testARealChangeIsWrittenForARunningTunnel() throws {
        try store(servers, running: false)
        XCTAssertEqual(try store(servers.reversed() + [native("SG10")], running: true), ServersOrder.Stored(changed: true, reordered: false))
        XCTAssertTrue(try tags().isEmpty == false)

        XCTAssertEqual(try store(Array(servers.dropLast()), running: true), ServersOrder.Stored(changed: true, reordered: false))

        var changed = Array(servers.dropLast())
        changed[0] = native("EE1", password: "other")
        XCTAssertEqual(try store(changed.reversed(), running: true), ServersOrder.Stored(changed: true, reordered: false))
        XCTAssertTrue(try String(contentsOfFile: path, encoding: .utf8).contains("other"))
    }

    func testFilesFromBeforeTheRecordReloadOnceAndAreKnownAfterThat() throws {
        // An install updated from a version without the record: the files are there, the record is not.
        try store(servers, running: false)
        try FileManager.default.removeItem(atPath: ServersOrder.recordPath(path))

        XCTAssertEqual(try store(servers.reversed(), running: true), ServersOrder.Stored(changed: true, reordered: false))
        XCTAssertTrue(try store(servers, running: true).reordered)
    }

    func testARefreshThatBringsNothingNewWritesTheMissingRecord() throws {
        try store(servers, running: false)
        try FileManager.default.removeItem(atPath: ServersOrder.recordPath(path))

        XCTAssertEqual(try store(servers, running: true), ServersOrder.Stored(changed: false, reordered: false))
        XCTAssertTrue(try store(servers.reversed(), running: true).reordered)
    }

    func testFilesSomethingElseRewroteAreNotTakenForTheRecordedOnes() throws {
        try store(servers, running: false)
        // An import, the repair at a start or the upgrade of saved configs writes the files without the record.
        let written = try String(contentsOfFile: path, encoding: .utf8)
        try (written + "\n").write(toFile: path, atomically: true, encoding: .utf8)

        XCTAssertEqual(try store(servers.reversed(), running: true), ServersOrder.Stored(changed: true, reordered: false))
    }

    func testASidecarSomethingElseRewroteIsNotTakenForTheRecordedOne() throws {
        try store(servers, running: false)
        let sidecar = ConfigGenerator.ttSidecarPath(path)
        try (try String(contentsOfFile: sidecar, encoding: .utf8) + " ").write(toFile: sidecar, atomically: true, encoding: .utf8)

        XCTAssertEqual(try store(servers.reversed(), running: true), ServersOrder.Stored(changed: true, reordered: false))
    }

    func testTheMarkOfFilesIsTheMarkOfWhatWasWritten() throws {
        let generated = try ConfigGenerator.generateFull(servers)
        try ConfigGenerator.writeAll(configPath: path, generated)

        XCTAssertEqual(ServersOrder.filesMark(configPath: path), ServersOrder.mark(generated))
        XCTAssertNil(ServersOrder.filesMark(configPath: folder.appendingPathComponent("none.json").path))
    }
}
