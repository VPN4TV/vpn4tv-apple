@testable import Library
import Foundation
import XCTest

/// The key server's generation signal. Port of GenerationWatchTest.kt.
final class GenerationWatchTests: XCTestCase {
    /// A clock that runs only when the test says so.
    private final class Clock {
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
    }

    private final class Rig {
        let clock = Clock()
        var server: GenerationWatch.Answer? = .init(generation: 1, spread: 120)
        var known: [Int64: Int64] = [7: 1]
        var comes = true
        /// What the key's own download carries after a refresh; nil: the server's number.
        var carried: Int64?
        var asked: [TimeInterval] = []
        var refreshed: [(id: Int64, at: TimeInterval)] = []
        private(set) var watch: GenerationWatch!

        init(spreadWait: TimeInterval = 0) {
            watch = GenerationWatch(
                schedule: { [clock] delay, action in clock.schedule(delay, action) },
                random: { min(spreadWait, $0) },
                ask: { [unowned self] in asked.append(clock.now); return server },
                known: { [unowned self] in known },
                refresh: { [unowned self] id in
                    refreshed.append((id, clock.now))
                    if comes { known[id] = carried ?? server!.generation }
                    return comes
                },
                poll: { 240 },
                now: { [clock] in clock.now }
            )
        }
    }

    func testTheAnswerIsANumberAndASpread() {
        XCTAssertEqual(GenerationWatch.parse("12\nspread=90\n"), .init(generation: 12, spread: 90))
        XCTAssertEqual(GenerationWatch.parse("3"), .init(generation: 3, spread: 120))
        XCTAssertEqual(GenerationWatch.parse("3\r\nspread=86400"), .init(generation: 3, spread: 600))
        XCTAssertEqual(GenerationWatch.parse("3\nspread=-5"), .init(generation: 3, spread: 120))
    }

    func testWhatIsNotANumberIsNoAnswer() {
        for text in ["", "\n", "abc", "<html>", "-1", "1.5", "12 34", "9999999999999999999999", "spread=120"] {
            XCTAssertNil(GenerationWatch.parse(text), text)
        }
        XCTAssertEqual(GenerationWatch.number(" 7 "), 7)
        XCTAssertNil(GenerationWatch.number(nil))
        XCTAssertNil(GenerationWatch.number("x"))
    }

    func testTheSameNumberChangesNothing() {
        let rig = Rig()
        rig.watch.start()
        rig.clock.advance(1000)
        XCTAssertEqual(rig.asked.count, 4)
        XCTAssertTrue(rig.refreshed.isEmpty)
    }

    func testAGreaterNumberRefreshesTheKeyOnceAfterAPartOfTheSpread() {
        let rig = Rig(spreadWait: 37)
        rig.server = .init(generation: 2, spread: 120)
        rig.watch.start()
        rig.clock.advance(1000)
        XCTAssertEqual(rig.refreshed.map(\.id), [7])
        XCTAssertEqual(rig.refreshed.first?.at, 277)
        XCTAssertEqual(rig.known[7], 2)
    }

    func testASmallerNumberAndNoAnswerChangeNothing() {
        let rig = Rig()
        rig.known[7] = 5
        rig.server = .init(generation: 4, spread: 120)
        rig.watch.start()
        rig.clock.advance(500)
        rig.server = nil
        rig.clock.advance(500)
        XCTAssertTrue(rig.refreshed.isEmpty)
    }

    func testADownloadThatFailsIsTriedAgainWithAGrowingPause() {
        let rig = Rig()
        rig.comes = false
        rig.server = .init(generation: 2, spread: 0)
        rig.watch.start()
        rig.clock.advance(3600)
        XCTAssertEqual(rig.refreshed.map(\.at), [240, 480, 720, 1200, 1920])
        rig.comes = true
        rig.clock.advance(400)
        XCTAssertEqual(rig.refreshed.count, 6)
        rig.clock.advance(2000)
        XCTAssertEqual(rig.refreshed.count, 6)
    }

    func testARefreshThatCameIsNotRepeatedForAKeyThatStillCarriesTheOldNumber() {
        let rig = Rig()
        rig.carried = 1
        rig.server = .init(generation: 2, spread: 0)
        rig.watch.start()
        rig.clock.advance(2000)
        XCTAssertEqual(rig.refreshed.count, 1)
        rig.server = .init(generation: 3, spread: 0)
        rig.clock.advance(300)
        XCTAssertEqual(rig.refreshed.count, 2)
    }

    func testEachKeyOfOurServerIsRefreshed() {
        let rig = Rig()
        rig.known[8] = 1
        rig.server = .init(generation: 2, spread: 0)
        rig.watch.start()
        rig.clock.advance(300)
        XCTAssertEqual(Set(rig.refreshed.map(\.id)), [7, 8])
    }

    func testWithNoKeyThatCarriesANumberNobodyIsAsked() {
        let rig = Rig()
        rig.known = [:]
        rig.watch.start()
        rig.clock.advance(1000)
        XCTAssertTrue(rig.asked.isEmpty)
    }

    func testARefreshUnderWayIsNotStartedAgainByTheNextPoll() {
        let rig = Rig(spreadWait: 500)
        rig.server = .init(generation: 2, spread: 600)
        rig.watch.start()
        rig.clock.advance(700)
        XCTAssertEqual(rig.refreshed.count, 0)
        rig.clock.advance(100)
        XCTAssertEqual(rig.refreshed.count, 1)
    }
}
