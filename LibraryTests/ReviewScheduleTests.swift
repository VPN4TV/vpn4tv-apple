@testable import Library
import Foundation
import XCTest

/// VPN4TV: the App Store rating request comes only once the VPN has been of
/// use: from the fifth connect on, on the third different day, once per
/// version, two weeks after the previous request at the soonest.
final class ReviewScheduleTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!
    private var calendar = Calendar(identifier: .gregorian)
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        suite = "vpn4tv.tests.review.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    private var schedule: VPN4TVReviewSchedule {
        VPN4TVReviewSchedule(defaults: defaults, calendar: calendar)
    }

    private func day(_ number: Int, hour: Int = 12) -> Date {
        start.addingTimeInterval(TimeInterval(number) * 86400 + TimeInterval(hour) * 3600)
    }

    func testNothingBeforeFiveConnects() {
        for number in 0 ..< 4 {
            schedule.recordConnect(at: day(number))
        }
        XCTAssertFalse(schedule.isDue(at: day(4), version: "5.5.0"))
        schedule.recordConnect(at: day(4))
        XCTAssertTrue(schedule.isDue(at: day(4), version: "5.5.0"))
    }

    func testFiveConnectsOnTwoDaysAreNotEnough() {
        for hour in 1 ... 4 {
            schedule.recordConnect(at: day(0, hour: hour))
        }
        schedule.recordConnect(at: day(1))
        XCTAssertFalse(schedule.isDue(at: day(1), version: "5.5.0"))
        schedule.recordConnect(at: day(2))
        XCTAssertTrue(schedule.isDue(at: day(2), version: "5.5.0"))
    }

    func testOncePerVersionAndTwoWeeksApart() {
        for number in 0 ..< 5 {
            schedule.recordConnect(at: day(number))
        }
        XCTAssertTrue(schedule.isDue(at: day(5), version: "5.5.0"))
        schedule.recordRequest(at: day(5), version: "5.5.0")
        XCTAssertFalse(schedule.isDue(at: day(40), version: "5.5.0"), "once per version")
        XCTAssertFalse(schedule.isDue(at: day(18), version: "5.6.0"), "a new version, but under two weeks")
        XCTAssertTrue(schedule.isDue(at: day(19), version: "5.6.0"))
    }
}
