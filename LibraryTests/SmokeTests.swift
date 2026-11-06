@testable import Library
import XCTest

final class SmokeTests: XCTestCase {
    func testLibraryLoads() {
        XCTAssertFalse(BridgeAuth.username.isEmpty)
    }
}
