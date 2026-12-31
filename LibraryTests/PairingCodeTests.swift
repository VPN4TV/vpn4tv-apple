@testable import Library
import Foundation
import XCTest

/// VPN4TV: the add-key screen keeps its ids for half an hour (Android's
/// PairingCodeTest).
final class PairingCodeTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        suite = "vpn4tv.tests.pairing.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    func testTheIdsStayForHalfAnHour() {
        let first = PairingCode.current(in: defaults, at: now)
        XCTAssertNotNil(first.digits.range(of: "^[0-9]{10}$", options: .regularExpression), first.digits)
        XCTAssertNotNil(UUID(uuidString: first.uuid))
        XCTAssertEqual(PairingCode.current(in: defaults, at: now), first)
        XCTAssertEqual(PairingCode.current(in: defaults, at: now + PairingCode.kept - 1), first)
        let next = PairingCode.current(in: defaults, at: now + PairingCode.kept)
        XCTAssertNotEqual(next.uuid, first.uuid)
        XCTAssertNotEqual(next.digits, first.digits)
    }

    func testIdsFromAClockThatWasAheadAreNotKept() {
        let first = PairingCode.current(in: defaults, at: now + 86400)
        XCTAssertNotEqual(PairingCode.current(in: defaults, at: now), first)
    }

    func testTheHalfHourCountsFromTheLastTimeTheyWereSeen() {
        let first = PairingCode.current(in: defaults, at: now)
        let later = now + PairingCode.kept + 60
        first.seen(in: defaults, at: later)
        XCTAssertEqual(PairingCode.current(in: defaults, at: later + PairingCode.kept - 1), first)
        // Ids that others have taken the place of keep nothing alive.
        PairingCode(uuid: "other", digits: "0").seen(in: defaults, at: later + PairingCode.kept)
        XCTAssertNotEqual(PairingCode.current(in: defaults, at: later + PairingCode.kept), first)
    }

    func testAKeyThatWasAddedEndsThem() {
        let first = PairingCode.current(in: defaults, at: now)
        PairingCode.used(in: defaults)
        // The screen is still there for a second: that does not bring them back.
        first.seen(in: defaults, at: now)
        XCTAssertNotEqual(PairingCode.current(in: defaults, at: now), first)
    }
}
