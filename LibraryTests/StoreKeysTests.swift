@testable import Library
import Foundation
import XCTest

/// The key bought as an App Store subscription, the part without StoreKit
/// (StorePlans, StoreKeys): which countries buy in the app, how the bot is
/// told, what the head's answers mean and which of its two addresses is
/// asked. After Android's PlayKeys and PlayBilling; links and numbers below
/// are made up.
final class StoreKeysTests: XCTestCase {
    // MARK: - StorePlans

    func testTheBotIsMarkedOnlyWhereTheKeyIsBoughtInTheApp() {
        let uuid = "11111111-2222-3333-4444-555555555555"
        XCTAssertEqual(StorePlans.botStart(uuid: uuid, inStore: true, version: "5.9.0"), "as_" + uuid + "_v5-9-0")
        XCTAssertEqual(StorePlans.botStart(uuid: uuid, inStore: false, version: "5.9.0"), uuid + "_v5-9-0")
        XCTAssertEqual(StorePlans.pollSource(inStore: true), "&src=as")
        XCTAssertEqual(StorePlans.pollSource(inStore: false), "")
        // Telegram takes at most 64 characters of [A-Za-z0-9_-] as a start value.
        let start = StorePlans.botStart(uuid: UUID().uuidString, inStore: true, version: "15.10.100")
        XCTAssertLessThanOrEqual(start.count, 64)
        XCTAssertNil(start.range(of: "[^A-Za-z0-9_-]", options: .regularExpression))
    }

    func testTheVersionBehindTheIdIsOneTheBotTakesOrNone() {
        // The bot's own rule (parseStart of the head, 2026-12-28): with anything else behind it the id is lost.
        XCTAssertEqual(StorePlans.appMark("5.9.0"), "_v5-9-0")
        XCTAssertEqual(StorePlans.appMark("5.9.0-beta2"), "_v5-9-0")
        for other in ["", "unknown", "5.9", "v5.9.0", "5.9.1000", "125.9.0"] { XCTAssertEqual(StorePlans.appMark(other), "", other) }
    }

    func testProductsAreTheFourTermsWeekToYear() {
        XCTAssertEqual(StorePlans.productIDs, [
            "vpn4tv_premium_p1w", "vpn4tv_premium_p1m", "vpn4tv_premium_p6m", "vpn4tv_premium_p1y",
        ])
        XCTAssertEqual(StorePlans.term(of: "vpn4tv_premium_p6m"), .halfYear)
        XCTAssertNil(StorePlans.term(of: "vpn4tv_premium_p2m"))
        XCTAssertNil(StorePlans.term(of: "other_p1m"))
        let shuffled = ["vpn4tv_premium_p1y", "unknown", "vpn4tv_premium_p1w", "vpn4tv_premium_p6m", "vpn4tv_premium_p1m"]
        XCTAssertEqual(shuffled.sorted { StorePlans.order(of: $0) < StorePlans.order(of: $1) }, StorePlans.productIDs + ["unknown"])
    }

    func testDevicesAreTributesAndPlays() {
        XCTAssertEqual(StorePlans.Term.week.devices, 3)
        XCTAssertEqual(StorePlans.Term.month.devices, 3)
        XCTAssertEqual(StorePlans.Term.halfYear.devices, 6)
        XCTAssertEqual(StorePlans.Term.year.devices, 6)
    }

    func testTrialDays() {
        XCTAssertEqual(StorePlans.days(3, .day), 3)
        XCTAssertEqual(StorePlans.days(1, .week), 7)
        XCTAssertEqual(StorePlans.days(2, .week), 14)
    }

    // MARK: - the head's answers

    private func outcome(_ status: Int, _ json: String) -> StoreKeys.Outcome {
        StoreKeys.outcomeOf(status: status, body: Data(json.utf8))
    }

    func testAKeyComesWithItsTermStateAndOrderNumber() {
        let answer = outcome(200, #"{"key":"https://api.vpn4tv.com/configs/1/abc","expiresAt":"2027-01-13T10:00:00Z","state":"grace","orderId":"2000000123456789"}"#)
        XCTAssertEqual(answer, .key(StoreKeys.Key(url: "https://api.vpn4tv.com/configs/1/abc", expiresAt: "2027-01-13T10:00:00Z", state: "grace", orderId: "2000000123456789")))
        XCTAssertTrue(answer.isFinal)
    }

    func testAKeyWithoutAStateIsActive() {
        guard case let .key(key) = outcome(200, #"{"key":"https://api.vpn4tv.com/configs/1/abc"}"#) else { return XCTFail("no key") }
        XCTAssertEqual(key.state, "active")
        XCTAssertNil(key.expiresAt)
        XCTAssertNil(key.orderId)
    }

    func testA200WithoutAKeyIsAskedAgain() {
        XCTAssertEqual(outcome(200, #"{"state":"active"}"#), .retryLater(why: "the answer has no key"))
        XCTAssertEqual(outcome(200, "not json"), .retryLater(why: "the answer has no key"))
        XCTAssertEqual(outcome(200, #"{"key":"null"}"#), .retryLater(why: "the answer has no key"))
    }

    func testPendingIsNotFinal() {
        XCTAssertEqual(outcome(202, #"{"state":"pending"}"#), .pending)
        XCTAssertFalse(StoreKeys.Outcome.pending.isFinal)
    }

    func testGoneSaysWhyAndIsFinal() {
        XCTAssertEqual(outcome(410, #"{"reason":"revoked","expiresAt":"2026-12-01T00:00:00Z"}"#), .gone(reason: "revoked", expiresAt: "2026-12-01T00:00:00Z"))
        XCTAssertEqual(outcome(410, ""), .gone(reason: "expired", expiresAt: nil))
        XCTAssertTrue(outcome(410, "").isFinal)
    }

    func testRefusedSaysWhyAndIsFinal() {
        XCTAssertEqual(outcome(400, #"{"reason":"family_shared"}"#), .refused(reason: "family_shared"))
        XCTAssertEqual(outcome(400, ""), .refused(reason: "bad request"))
        XCTAssertTrue(outcome(400, "").isFinal)
    }

    func testTheRestIsAskedAgainLater() {
        XCTAssertEqual(outcome(503, #"{"reason":"apple_disabled"}"#), .retryLater(why: "HTTP 503: apple_disabled"))
        XCTAssertEqual(outcome(429, ""), .retryLater(why: "HTTP 429"))
        XCTAssertEqual(outcome(502, "<html>"), .retryLater(why: "HTTP 502"))
        XCTAssertFalse(outcome(503, "").isFinal)
    }

    // MARK: - the request and the two addresses

    func testTheBodyCarriesTheFourFields() throws {
        let body = StoreKeys.requestBody(signedTransaction: "aaa.bbb.ccc", productID: "vpn4tv_premium_p1m",
                                         accountToken: "11111111-2222-3333-4444-555555555555", bundleID: "com.vpn4tv.client")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
        XCTAssertEqual(json, [
            "bundleId": "com.vpn4tv.client",
            "productId": "vpn4tv_premium_p1m",
            "signedTransaction": "aaa.bbb.ccc",
            "appAccountToken": "11111111-2222-3333-4444-555555555555",
        ])
    }

    /// Records the addresses asked and answers each with what the test gives.
    private final class Head: @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [Result<(Int, String), Error>]
        private(set) var asked: [String] = []

        init(_ answers: [Result<(Int, String), Error>]) {
            self.answers = answers
        }

        var post: StoreKeys.Post {
            { url, _ in
                let answer: Result<(Int, String), Error> = self.lock.withLock {
                    self.asked.append(url)
                    return self.answers.isEmpty ? .failure(URLError(.badServerResponse)) : self.answers.removeFirst()
                }
                let (status, text) = try answer.get()
                return (status, Data(text.utf8))
            }
        }
    }

    private func redeem(_ head: Head, doors: String? = nil) async -> StoreKeys.Outcome {
        let mirrors = Mirrors(store: MirrorsTests.store(), keys: MirrorsTests.keys, own: doors.flatMap { MirrorsTests.read(MirrorsTests.of(5, $0)) }) { _, _ in throw URLError(.timedOut) }
        return await StoreKeys.redeem(signedTransaction: "aaa.bbb.ccc", productID: "vpn4tv_premium_p1m",
                                      accountToken: UUID().uuidString, bundleID: "com.vpn4tv.client", mirrors: mirrors, post: head.post)
    }

    private let keyAnswer = #"{"key":"https://api.vpn4tv.com/configs/1/abc","state":"active"}"#

    func testAnAnswerFromTheHeadIsTakenWithoutTheMirror() async {
        let head = Head([.success((200, keyAnswer))])
        guard case .key = await redeem(head) else { return XCTFail("no key") }
        XCTAssertEqual(head.asked, ["https://api.vpn4tv.com/apple/purchase"])
    }

    func testAFinalRefusalIsNotCarriedToTheMirror() async {
        let head = Head([.success((410, #"{"reason":"expired"}"#))])
        let answer = await redeem(head)
        XCTAssertEqual(answer, .gone(reason: "expired", expiresAt: nil))
        XCTAssertEqual(head.asked.count, 1)
    }

    func testAHeadThatDoesNotAnswerSendsThePurchaseToTheMirror() async {
        let head = Head([.failure(URLError(.timedOut)), .success((200, keyAnswer))])
        guard case .key = await redeem(head) else { return XCTFail("no key") }
        XCTAssertEqual(head.asked, ["https://api.vpn4tv.com/apple/purchase", "https://bell.a4e.ar/apple/purchase"])
    }

    func testA503FromTheHeadSendsThePurchaseToTheMirror() async {
        let head = Head([.success((503, "")), .success((200, keyAnswer))])
        guard case .key = await redeem(head) else { return XCTFail("no key") }
        XCTAssertEqual(head.asked.count, 2)
    }

    func testAPurchaseFindsItsWayByTheMirrorsOfTheListWhenNobodyAnswers() async {
        let head = Head([.failure(URLError(.timedOut)), .failure(URLError(.timedOut)), .success((200, keyAnswer))])
        guard case .key = await redeem(head, doors: "https://one.example") else { return XCTFail("no key") }
        XCTAssertEqual(head.asked.last, "https://one.example/apple/purchase")
        // Reached and not ready: the same would be heard at every door.
        let busy = Head([.failure(URLError(.timedOut)), .success((503, ""))])
        _ = await redeem(busy, doors: "https://one.example")
        XCTAssertEqual(busy.asked.count, 2)
    }

    func testWhenNeitherAnswersThePurchaseIsAskedAgainLater() async {
        let head = Head([.failure(URLError(.timedOut)), .success((502, ""))])
        let answer = await redeem(head)
        XCTAssertEqual(answer, .retryLater(why: "HTTP 502"))
        XCTAssertFalse(answer.isFinal)
        XCTAssertEqual(head.asked.count, 2)
    }

    // MARK: - what is kept about a purchase

    func testWhatTheHeadSaidIsKeptByKeyLink() {
        let first = StoreKeys.Key(url: "https://api.vpn4tv.com/configs/1/abc", expiresAt: "2027-01-13T10:00:00Z", state: "active", orderId: "2000000123")
        var kept = StoreKeys.remembering(first, productID: "vpn4tv_premium_p1m", in: "")
        XCTAssertEqual(StoreKeys.bought(for: first.url, in: kept),
                       StoreKeys.Bought(orderId: "2000000123", state: "active", expiresAt: "2027-01-13T10:00:00Z", productId: "vpn4tv_premium_p1m"))
        // A renewal or a change of term writes over the same key's record.
        let renewed = StoreKeys.Key(url: first.url, expiresAt: "2028-01-13T10:00:00Z", state: "active", orderId: "2000000123")
        kept = StoreKeys.remembering(renewed, productID: "vpn4tv_premium_p1y", in: kept)
        XCTAssertEqual(StoreKeys.bought(for: first.url, in: kept)?.productId, "vpn4tv_premium_p1y")
        XCTAssertEqual(StoreKeys.bought(for: first.url, in: kept)?.expiresAt, "2028-01-13T10:00:00Z")
        XCTAssertNil(StoreKeys.bought(for: "https://api.vpn4tv.com/configs/2/def", in: kept))
        XCTAssertNil(StoreKeys.bought(for: nil, in: kept))
        XCTAssertNil(StoreKeys.bought(for: "", in: kept))
    }

    func testAnUnreadableRecordCountsAsNone() {
        XCTAssertNil(StoreKeys.bought(for: "https://api.vpn4tv.com/configs/1/abc", in: "{broken"))
        let key = StoreKeys.Key(url: "https://api.vpn4tv.com/configs/1/abc", expiresAt: nil, state: "active", orderId: nil)
        let kept = StoreKeys.remembering(key, productID: "vpn4tv_premium_p1w", in: "{broken")
        XCTAssertEqual(StoreKeys.bought(for: key.url, in: kept)?.productId, "vpn4tv_premium_p1w")
    }

    func testTheLatestTermWinsARestore() {
        let older = StoreKeys.Key(url: "https://api.vpn4tv.com/configs/1/abc", expiresAt: "2026-12-20T00:00:00Z", state: "active", orderId: "1")
        let newer = StoreKeys.Key(url: "https://api.vpn4tv.com/configs/2/def", expiresAt: "2027-06-01T00:00:00Z", state: "active", orderId: "2")
        let unknown = StoreKeys.Key(url: "https://api.vpn4tv.com/configs/3/ghi", expiresAt: nil, state: "active", orderId: "3")
        XCTAssertEqual(StoreKeys.latest([older, newer, unknown]), newer)
        XCTAssertEqual(StoreKeys.latest([unknown]), unknown)
        XCTAssertNil(StoreKeys.latest([]))
    }

    func testReportLinesNameTheCountryAndTheOrdersWithoutLinks() {
        let key = StoreKeys.Key(url: "https://api.vpn4tv.com/configs/1/abc", expiresAt: "2027-01-13T10:00:00Z", state: "active", orderId: "2000000123")
        let kept = StoreKeys.remembering(key, productID: "vpn4tv_premium_p1m", in: "")
        XCTAssertEqual(StoreKeys.reportLines(country: "USA", kept: kept), [
            "store: country USA",
            "store purchase: order 2000000123, vpn4tv_premium_p1m, active, until 2027-01-13T10:00:00Z",
        ])
        XCTAssertEqual(StoreKeys.reportLines(country: "", kept: ""), ["store: country unknown"])
        XCTAssertFalse(StoreKeys.reportLines(country: "USA", kept: kept).joined().contains("configs"))
    }
}
