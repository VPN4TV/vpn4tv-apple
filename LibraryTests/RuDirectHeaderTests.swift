@testable import Library
import Foundation
import XCTest

/// x-vpn4tv-ru-vpn: the extra names our server keeps on the VPN (Android's
/// HwidService.parseNameList, SubscriptionInfo.parseNameList here). Port of RuDirectHeaderTest.kt.
final class RuDirectHeaderTests: XCTestCase {
    func testNamesAreCleanedUp() {
        XCTAssertEqual(SubscriptionInfo.parseNameList(" A.ru , b.su,,.c.ru "), ["a.ru", "b.su", ".c.ru"])
        XCTAssertEqual(SubscriptionInfo.parseNameList("xn--p1ai"), ["xn--p1ai"])
    }

    func testAnythingElseIsDropped() {
        XCTAssertEqual(SubscriptionInfo.parseNameList(nil), [])
        XCTAssertEqual(SubscriptionInfo.parseNameList("  "), [])
        XCTAssertEqual(SubscriptionInfo.parseNameList("ok.ru,bad name.ru,\"q\".ru,a/b.ru,..,x..y.ru,\(String(repeating: "a", count: 254))"), ["ok.ru"])
        XCTAssertEqual(SubscriptionInfo.parseNameList("dup.ru,DUP.ru"), ["dup.ru"])
        XCTAssertEqual(SubscriptionInfo.parseNameList((1 ... 600).map { "n\($0).ru" }.joined(separator: ",")).count, 500)
    }
}
