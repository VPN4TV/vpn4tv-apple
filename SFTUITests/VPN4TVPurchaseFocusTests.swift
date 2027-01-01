import XCTest

// VPN4TV: the purchase screen walked with the remote. The focus moves in a
// straight line; «Restore Purchases» (left column) and «Close» (middle of the
// screen) did not reach each other (59203, seen on the owner's Apple TV).
//   xcodebuild test -scheme SFT -only-testing:SFTUITests/VPN4TVPurchaseFocusTests ...
@MainActor
final class VPN4TVPurchaseFocusTests: XCTestCase {
    private let app = XCUIApplication()

    private func press(_ button: XCUIRemote.Button) {
        XCUIRemote.shared.press(button)
        Thread.sleep(forTimeInterval: 0.5)
    }

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
        let focused = app.buttons.allElementsBoundByIndex.first { $0.hasFocus }?.label ?? "-"
        print("VPN4TV-TEST \(name): focus on «\(focused)»")
    }

    func testTermsAndCloseReachEachOther() {
        walk(shot: "buy")
    }

    /// The App Store gave no terms: «Restore Purchases» is alone there.
    func testRestoreAloneAndCloseReachEachOther() {
        walk(shot: "buyempty")
        XCTAssertTrue(app.buttons["Restore Purchases"].hasFocus, "«Restore Purchases» is not reached from «Close»")
    }

    private func walk(shot: String) {
        // The sample terms answer only in the screenshot copy of the app.
        app.launchArguments = ["-FASTLANE_SNAPSHOT", "YES", "-vpn4tv.ui_tests", "YES", "-vpn4tv.data_notice_shown", "YES",
                               "-vpn4tv.shot", shot, "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let restore = app.buttons["Restore Purchases"]
        let close = app.buttons["Close"]
        if !restore.waitForExistence(timeout: 12) {
            let add = app.buttons["Buy or Add a Key"]
            for _ in 0 ..< 10 where !add.hasFocus {
                press(.down)
            }
            press(.select)
        }
        XCTAssertTrue(restore.waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 2)
        capture("1 opened")

        for _ in 0 ..< 10 where !restore.hasFocus {
            press(.down)
        }
        capture("2 restore")
        XCTAssertTrue(restore.hasFocus, "«Restore Purchases» is not reached going down")
        press(.down)
        capture("3 down from restore")
        XCTAssertTrue(close.hasFocus, "«Close» is not reached from «Restore Purchases»")
        press(.up)
        capture("4 up from close")
        XCTAssertFalse(close.hasFocus, "the focus does not leave «Close»")

        // The other column: one's own key over the local network.
        let local = app.buttons["Add over Local Network"]
        for _ in 0 ..< 10 where !restore.hasFocus && !local.hasFocus {
            press(.up)
        }
        if !local.hasFocus { press(.right) }
        capture("5 the other column")
        XCTAssertTrue(local.hasFocus, "«Add over Local Network» is not reached from the prices")
        press(.down)
        capture("6 down from the other column")
        XCTAssertTrue(close.hasFocus, "«Close» is not reached from «Add over Local Network»")
        press(.up)
        press(.left)

        let first = app.buttons["vpn4tv.plan.p1y"]
        guard first.exists else { return }
        for _ in 0 ..< 10 where !first.hasFocus {
            press(.up)
        }
        capture("7 first term")
        XCTAssertTrue(first.hasFocus, "the first term is not reached going up")
        press(.right)
        capture("8 right from the first term")
        XCTAssertTrue(local.hasFocus, "«Add over Local Network» is not reached from the first term")
    }
}
