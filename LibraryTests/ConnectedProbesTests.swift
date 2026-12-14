@testable import Library
import Foundation
import XCTest

/// A server is probed again right after its bridge's client has connected.
/// Port of ConnectedProbesTest.kt.
final class ConnectedProbesTests: XCTestCase {
    /// A clock that runs only when the test says so.
    private final class Timer {
        private var jobs: [(at: TimeInterval, action: () -> Void)] = []
        private(set) var now: TimeInterval = 0

        func schedule(_ delay: TimeInterval, _ action: @escaping () -> Void) {
            jobs.append((now + delay, action))
        }

        func advance(_ seconds: TimeInterval) {
            let until = now + seconds
            while let index = jobs.indices.filter({ jobs[$0].at <= until + 1e-9 }).min(by: { jobs[$0].at < jobs[$1].at }) {
                let job = jobs.remove(at: index)
                now = job.at
                job.action()
            }
            now = until
        }

        var waiting: Int { jobs.count }
    }

    private let timer = Timer()
    private var asked: [(at: TimeInterval, tag: String)] = []

    /// The core takes a request from `coreUpAt` on.
    private func probes(coreUpAt: TimeInterval = 0, attempts: Int = ConnectedProbes.attempts) -> ConnectedProbes {
        ConnectedProbes(schedule: timer.schedule, attempts: attempts) { [unowned self] tag in
            asked.append((timer.now, tag))
            return timer.now >= coreUpAt - 1e-9
        }
    }

    private func times() -> [Int] { asked.map { Int(($0.at * 1000).rounded()) } }

    func testProbesOnceAfterTheConnectionSettles() {
        let probes = probes()
        probes.connected("FI10T")
        timer.advance(ConnectedProbes.settle - 0.001)
        XCTAssertTrue(asked.isEmpty)
        timer.advance(0.001)
        XCTAssertEqual(times(), [700])
        XCTAssertEqual(asked.map(\.tag), ["FI10T"])
        timer.advance(60)
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(timer.waiting, 0)
    }

    func testConnectionsOfOneServerWhileItWaitsAreOneProbe() {
        let probes = probes()
        probes.connected("FI10T")
        timer.advance(0.3)
        probes.connected("FI10T")
        timer.advance(0.3)
        probes.connected("FI10T")
        timer.advance(60)
        XCTAssertEqual(times(), [700])
    }

    func testALaterConnectionIsProbedAgain() {
        let probes = probes()
        probes.connected("FI10T")
        timer.advance(5)
        probes.connected("FI10T") // the connection was lost and came back
        timer.advance(5)
        XCTAssertEqual(times(), [700, 5700])
    }

    func testEachServerHasItsOwnProbe() {
        let probes = probes()
        probes.connected("FI10T")
        timer.advance(0.1)
        probes.connected("US10T")
        timer.advance(60)
        XCTAssertEqual(times(), [700, 800])
        XCTAssertEqual(asked.map(\.tag), ["FI10T", "US10T"])
    }

    func testAsksAgainUntilTheCoreTakesIt() {
        let probes = probes(coreUpAt: 3)
        probes.connected("FI10T")
        timer.advance(60)
        XCTAssertEqual(times(), [700, 1700, 2700, 3700])
        XCTAssertEqual(timer.waiting, 0)
    }

    func testGivesUpOnACoreThatNeverTakesIt() {
        let probes = probes(coreUpAt: .infinity, attempts: 3)
        probes.connected("FI10T")
        timer.advance(60)
        XCTAssertEqual(asked.count, 3)
        XCTAssertEqual(timer.waiting, 0)
        // Not stuck: the next connection of the same server is probed.
        probes.connected("FI10T")
        timer.advance(0.7)
        XCTAssertEqual(asked.count, 4)
    }

    func testNothingIsAskedAfterTheBridgesStopped() {
        let probes = probes(coreUpAt: 10)
        probes.connected("FI10T")
        timer.advance(1.8) // asked twice, the core not up yet
        XCTAssertEqual(asked.count, 2)
        probes.reset()
        timer.advance(60)
        XCTAssertEqual(asked.count, 2)
        // The bridges of the next start are served as usual.
        probes.connected("FI10T")
        timer.advance(0.7)
        XCTAssertEqual(asked.count, 3)
    }

    func testReadsTheBridgeOutboundsOfAConfig() {
        let config = """
        {"outbounds": [
          {"type": "urltest", "tag": "auto", "outbounds": ["FI10T", "FI10"]},
          {"type": "socks", "tag": "FI10T", "server": "127.0.0.1", "server_port": 59218, "version": "5"},
          {"type": "socks", "tag": "FI10T h3", "server": "127.0.0.1", "server_port": 59219, "version": "5"},
          {"type": "socks", "tag": "someone's own proxy", "server": "192.0.2.7", "server_port": 59220},
          {"type": "vless", "tag": "FI10", "server": "127.0.0.1", "server_port": 55218},
          {"type": "socks", "tag": "", "server": "127.0.0.1", "server_port": 59221},
          {"type": "direct", "tag": "direct"}
        ]}
        """
        XCTAssertEqual(ConnectedProbes.tagsByPort(config, host: "127.0.0.1"), [59218: "FI10T", 59219: "FI10T h3"])
    }

    func testAConfigThatDoesNotReadHasNoBridges() {
        XCTAssertEqual(ConnectedProbes.tagsByPort("", host: "127.0.0.1"), [:])
        XCTAssertEqual(ConnectedProbes.tagsByPort("{", host: "127.0.0.1"), [:])
        XCTAssertEqual(ConnectedProbes.tagsByPort("{}", host: "127.0.0.1"), [:])
    }

    /// The tags are kept by the port a bridge has on this install, where the library reports it.
    func testTheTagsFollowThisInstallsPorts() {
        let canonical = BridgePorts.base + BridgePorts.trusttunnelOffset
        let config = """
        {"outbounds": [
          {"type": "socks", "tag": "FI10T", "server": "\(BridgePorts.socksHost)", "server_port": \(canonical), "version": "5"}
        ]}
        """
        // The install's own base lives in the app group, which a test host has not: a base of the test's.
        XCTAssertEqual(BridgeOrchestrator.trustTunnelTags(of: config) { $0 + 1234 }, [canonical + 1234: "FI10T"])
    }
}
