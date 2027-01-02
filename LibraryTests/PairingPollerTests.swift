@testable import Library
import Network
import XCTest

/// The question of the add-key screen (PairingPoller). The tests hold both ends: every question comes to them, and they
/// say when it connects and what it gets. So what happens first is theirs to say, not the machine's speed. The same
/// cases as PairingPollerTest.kt on Android.
final class PairingPollerTests: XCTestCase {
    private static let nothing = #"{"type":"timeout"}"#
    private static let key = #"{"type":"vpn_config_processed","config":["https://api/configs/1/x"]}"#
    private static let long: TimeInterval = 60

    private final class Call: @unchecked Sendable {
        let at: String
        let connects: @Sendable () -> Void
        private let lock = NSLock()
        private var reply: CheckedContinuation<InfraAnchor.Response, Error>?
        private var result: Result<InfraAnchor.Response, Error>?
        private var gone = false
        init(_ at: String, _ connects: @escaping @Sendable () -> Void) { self.at = at; self.connects = connects }
        func wait() async throws -> InfraAnchor.Response {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    lock.lock()
                    if let result { lock.unlock(); continuation.resume(with: result) } else { reply = continuation; lock.unlock() }
                }
            } onCancel: {
                lock.lock(); gone = true; lock.unlock()
                end(.failure(CancellationError()))
            }
        }
        private func end(_ result: Result<InfraAnchor.Response, Error>) {
            lock.lock()
            guard self.result == nil else { lock.unlock(); return }
            self.result = result
            let reply = reply
            self.reply = nil
            lock.unlock()
            reply?.resume(with: result)
        }
        func says(_ body: String, _ status: Int = 200) { end(.success(InfraAnchor.Response(status: status, headers: [:], body: Data(body.utf8)))) }
        func fails() { end(.failure(URLError(.networkConnectionLost))) }
        var letGo: Bool { lock.lock(); defer { lock.unlock() }; return gone }
    }

    private final class Trial: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: [Call] = []
        private var count = 0
        private var doors: [String] = []
        let working = PairingPoller.Working()
        private let known: [String]
        private let others: [String]
        init(known: [String] = [], others: [String] = []) { self.known = known; self.others = others; working.name = "api" }

        private func place(_ name: String, _ id: String) -> PairingPoller.Place {
            PairingPoller.Place(name: name, url: "https://\(name)/\(id)") { connected in
                let call = Call("\(name) \(id)", connected)
                self.lock.lock(); self.waiting.append(call); self.lock.unlock()
                return try await call.wait()
            }
        }

        func poller(join: TimeInterval = PairingPollerTests.long, others after: TimeInterval = PairingPollerTests.long, pause: TimeInterval = PairingPollerTests.long) -> PairingPoller {
            let known = known, others = others
            return PairingPoller(places: PairingPoller.Places(
                usual: { [self.place("api", $0), self.place("bell", $0)] },
                known: { id in known.map { self.place($0, id) } },
                others: { id in
                    self.lock.lock(); self.count += 1; self.lock.unlock()
                    return others.map { self.place($0, id) }
                },
                answered: { place in self.lock.lock(); self.doors.append(place.name); self.lock.unlock() }
            ), times: PairingPoller.Times(joinAfter: join, othersAfter: after, longPause: pause), working: working)
        }

        func next(_ at: String, file: StaticString = #filePath, line: UInt = #line) async -> Call {
            for _ in 0 ..< 500 {
                lock.lock()
                let call = waiting.isEmpty ? nil : waiting.removeFirst()
                lock.unlock()
                if let call {
                    XCTAssertEqual(call.at, at, file: file, line: line)
                    return call
                }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTFail("no question at \(at)", file: file, line: line)
            return Call(at) {}
        }
        var noMore: Bool { lock.lock(); defer { lock.unlock() }; return waiting.isEmpty }
        var searches: Int { lock.lock(); defer { lock.unlock() }; return count }
        var answeredAt: [String] { lock.lock(); defer { lock.unlock() }; return doors }
    }

    private func type(_ answer: PairingPoller.Answer) -> String {
        switch answer {
        case let .json(json, _): json["type"] as? String ?? "?"
        case let .nobody(reached): reached ? "fault" : "nobody"
        }
    }

    private func until(_ what: String, _ done: () -> Bool) async {
        for _ in 0 ..< 500 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(done(), what)
    }

    func testAMainAddressThatConnectsIsAskedAlone() async {
        let trial = Trial(), poller = trial.poller(join: 0.3)
        async let answer = poller.ask("a")
        let call = await trial.next("api a")
        call.connects()
        try? await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertTrue(trial.noMore, "the mirror is not needed")
        call.says(Self.nothing)
        let got = await answer
        XCTAssertEqual(type(got), "timeout")
        XCTAssertEqual(trial.working.name, "api")
    }

    func testASilentMainAddressIsJoinedByTheMirrorAndLetGoOfOnceThatAnswers() async {
        let trial = Trial(), poller = trial.poller(join: 0.02)
        async let answer = poller.ask("a")
        let main = await trial.next("api a"), mirror = await trial.next("bell a")
        mirror.connects()
        mirror.says(Self.nothing)
        let got = await answer
        XCTAssertEqual(type(got), "timeout")
        await until("let go of") { main.letGo }
        // An empty answer is an answer: from now on the mirror first, for the other id as well.
        XCTAssertEqual(trial.working.name, "bell")
        async let second = poller.ask("b")
        await trial.next("bell b").says(Self.key)
        let other = await second
        XCTAssertEqual(type(other), "vpn_config_processed")
    }

    func testASlowMainAddressIsNotGivenUpAndOneThatFailsHandsOverAtOnce() async {
        let slow = Trial()
        async let first = slow.poller(join: 0.02).ask("a")
        let main = await slow.next("api a"), mirror = await slow.next("bell a")
        main.connects()
        main.says(Self.key)
        var got = await first
        XCTAssertEqual(type(got), "vpn_config_processed")
        await until("let go of") { mirror.letGo }
        XCTAssertEqual(slow.working.name, "api")
        let failing = Trial()
        async let second = failing.poller().ask("a")
        await failing.next("api a").fails()
        await failing.next("bell a").says(Self.nothing)
        got = await second
        XCTAssertEqual(type(got), "timeout")
        // A page of the network's own, or an error of a server's, is no answer.
        for (status, body) in [(200, "<html>Please log in</html>"), (502, Self.key)] {
            let page = Trial()
            async let third = page.poller().ask("a")
            let login = await page.next("api a")
            login.connects()
            login.says(body, status)
            await page.next("bell a").says(Self.key)
            got = await third
            XCTAssertEqual(type(got), "vpn_config_processed")
        }
    }

    func testAMirrorThatFailedIsAskedAgainWhileTheMainAddressIsSilentAndNotWhileTheOtherHoldsTheQuestion() async {
        let silent = Trial()
        async let first = silent.poller(join: 0.02, pause: 0.001).ask("a")
        let main = await silent.next("api a")
        var mirror = await silent.next("bell a")
        mirror.connects()
        mirror.fails()
        await silent.next("bell a").fails()
        mirror = await silent.next("bell a")
        mirror.connects()
        mirror.says(Self.key)
        var got = await first
        XCTAssertEqual(type(got), "vpn_config_processed")
        await until("let go of") { main.letGo }
        let holding = Trial()
        async let second = holding.poller(join: 0.2, pause: 0.1).ask("a")
        await holding.next("api a").fails()
        mirror = await holding.next("bell a")
        mirror.connects()
        try? await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertTrue(holding.noMore)
        mirror.says(Self.nothing)
        got = await second
        XCTAssertEqual(type(got), "timeout")
    }

    func testNobodyAnswersOrOurServerIsAtFault() async {
        let shut = Trial()
        async let answer = shut.poller().ask("a")
        await shut.next("api a").fails()
        await shut.next("bell a").fails()
        var got = await answer
        XCTAssertEqual(type(got), "nobody")
        XCTAssertEqual(shut.searches, 1, "the mirrors of the list were looked for")
        // Both are reached and answer 502 at once while our server restarts: nothing the user could check.
        let fault = Trial(others: ["door"])
        async let again = fault.poller().ask("a")
        for at in ["api a", "bell a"] {
            let call = await fault.next(at)
            call.connects()
            call.fails()
        }
        got = await again
        XCTAssertEqual(type(got), "fault")
        XCTAssertEqual(fault.searches, 0, "the way is open")
    }

    func testTheMirrorsOfTheListJoinWhenTheNetworkIsShut() async {
        let fail = Trial(others: ["door"])
        async let first = fail.poller().ask("id")
        await fail.next("api id").fails()
        await fail.next("bell id").fails()
        await fail.next("door id").says(Self.key)
        var got = await first
        XCTAssertEqual(type(got), "vpn_config_processed")
        XCTAssertEqual(fail.answeredAt, ["door"])
        XCTAssertEqual(fail.working.name, "api", "a mirror has no place among the usual two")

        let silent = Trial(others: ["door"])
        async let second = silent.poller(others: 0.001).ask("id")
        let main = await silent.next("api id")
        await silent.next("door id").says(Self.nothing)
        got = await second
        XCTAssertEqual(type(got), "timeout")
        await until("let go of") { main.letGo }

        let known = Trial(known: ["door"], others: ["door", "other"])
        async let third = known.poller().ask("id")
        _ = await known.next("api id")
        await known.next("door id").says(Self.nothing)
        got = await third
        XCTAssertEqual(type(got), "timeout")
        XCTAssertEqual(known.searches, 0, "no search while one answers")

        let none = Trial(others: ["door"])
        async let fourth = none.poller().ask("id")
        for at in ["api id", "bell id", "door id"] { await none.next(at).fails() }
        got = await fourth
        XCTAssertEqual(type(got), "nobody")
        XCTAssertEqual(none.searches, 1, "once per question")
    }

    func testACancelEndsTheQuestionAndItsConnections() async {
        let trial = Trial(), poller = trial.poller(join: 0.02)
        let asking = Task { await poller.ask("a") }
        let main = await trial.next("api a"), mirror = await trial.next("bell a")
        asking.cancel()
        let got = await asking.value
        XCTAssertEqual(type(got), "nobody")
        await until("let go of") { main.letGo && mirror.letGo }
    }

    func testAConnectionStandsOnlyWithTLS() async throws {
        // A server that takes the connection and never says a word: what a network does that drops the handshake.
        let listener = try NWListener(using: .tcp, on: .any)
        let taken = expectation(description: "taken")
        listener.newConnectionHandler = { $0.start(queue: .global()); taken.fulfill() }
        let ready = expectation(description: "ready")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.start(queue: .global())
        await fulfillment(of: [ready], timeout: 5)
        let port = try XCTUnwrap(listener.port?.rawValue)
        let connected = expectation(description: "connected")
        connected.isInverted = true
        let asking = Task { try await InfraAnchor.connectionGet("https://bell.a4e.ar:\(port)/poll", address: "127.0.0.1", headers: [:], timeout: 30) { connected.fulfill() } }
        await fulfillment(of: [taken], timeout: 5)
        await fulfillment(of: [connected], timeout: 0.3)
        asking.cancel()
        let result = await asking.result
        XCTAssertThrowsError(try result.get())
        listener.cancel()
    }
}
