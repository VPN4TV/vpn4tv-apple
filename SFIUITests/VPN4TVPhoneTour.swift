import XCTest

// VPN4TV: a walk over the iPhone screens for the design review against Apple's
// Human Interface Guidelines: a screenshot and the element tree of each screen,
// kept in the result bundle. It runs on the owner's phone, so it taps only what
// opens a screen, the connect button and the sheets' close: no toggles, no
// links out of the app (Telegram, App Store), no copying, nothing sent; the
// tunnel ends as it was found.
//   ~/vpn4tv-tools/apple-tests/phone-tour.sh
@MainActor
final class VPN4TVPhoneTour: XCTestCase {
    private let app = XCUIApplication()
    private var shot = 0

    // Settings rows that open a screen of their own, in English and Russian.
    private let screens = [
        ("App", "Приложение"), ("Auto-Connect", "Автоподключение"), ("Packet Tunnel", "Туннель"),
        ("Import from Link or Key", "Импорт по ссылке или ключу"), ("Core", "Ядро"),
        ("Diagnostics", "Диагностика"), ("Data & Privacy", "Данные и конфиденциальность"),
        ("Open-Source Licenses", "Лицензии с открытым кодом"), ("Routes", "Маршруты"),
    ]

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    private func capture(_ name: String) {
        shot += 1
        Thread.sleep(forTimeInterval: 1.0)
        let label = String(format: "%02d %@", shot, name)
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = label
        image.lifetime = .keepAlways
        add(image)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = label + " tree"
        tree.lifetime = .keepAlways
        add(tree)
        print("VPN4TV-TEST shot \(label)")
    }

    private var status: XCUIElement {
        app.staticTexts["vpn4tv.status"]
    }

    private func state() -> String {
        (status.value as? String) ?? ""
    }

    /// `-vpn4tv.ui_tests YES` on every launch: the home screen's status carries
    /// its language-independent key (`state()`) only under the tests, where
    /// VoiceOver does not read it after the status.
    private func launch(_ arguments: [String] = []) {
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-vpn4tv.ui_tests", "YES"] + arguments
        app.launch()
        let notice = app.buttons["vpn4tv.dataNotice.continue"]
        if arguments.isEmpty, notice.waitForExistence(timeout: 4) {
            notice.tap()
        }
    }

    private func toggle(to wanted: String) {
        guard tapIfVisible(app.buttons["vpn4tv.connect"], "the connect button") else { return }
        let reached = NSPredicate(format: "value == %@", wanted)
        if XCTWaiter.wait(for: [expectation(for: reached, evaluatedWith: status)], timeout: 45) != .completed {
            XCTFail("the status stayed \(state()), wanted \(wanted)")
        }
        print("VPN4TV-TEST status \(state())")
    }

    /// The sheet's own close button (the first button of some navigation bar
    /// may be the screen under the sheet): by its identifier where the bar
    /// keeps it, else the system close button by its name (Home's bar has no
    /// close button).
    private func sheetCloseButton() -> XCUIElement {
        let byIdentifier = app.buttons["vpn4tv.sheetClose"]
        if byIdentifier.exists {
            return byIdentifier
        }
        return app.navigationBars.buttons.matching(NSPredicate(format: "label IN %@", ["Закрыть", "Close"])).firstMatch
    }

    /// The sheet's close button, else a swipe down.
    private func closeSheet() {
        let close = sheetCloseButton()
        if close.waitForExistence(timeout: 2), close.isHittable {
            close.tap()
        } else {
            app.swipeDown(velocity: .fast)
        }
        Thread.sleep(forTimeInterval: 0.8)
    }

    /// Taps only what is on screen: tap() on an element under a sheet taps the
    /// sheet at its place (2026-11-08 it selected servers on the owner's phone).
    @discardableResult
    private func tapIfVisible(_ element: XCUIElement, _ name: String) -> Bool {
        guard element.waitForExistence(timeout: 10), element.isHittable else {
            XCTFail("\(name) is not on screen: not tapped")
            return false
        }
        element.tap()
        return true
    }

    private func tab(_ index: Int) {
        let button = app.tabBars.buttons.element(boundBy: index)
        if button.waitForExistence(timeout: 5) {
            button.tap()
        }
    }

    func testHome() throws {
        launch()
        XCTAssertTrue(status.waitForExistence(timeout: 30), "no status on the home screen")
        let wasConnected = state() == "connected"
        print("VPN4TV-TEST found \(state())")
        if !wasConnected {
            capture("home disconnected")
            toggle(to: "connected")
            Thread.sleep(forTimeInterval: 3)
        }
        capture("home connected")

        if tapIfVisible(app.buttons["vpn4tv.servers"], "the server button") {
            capture("servers")
            app.swipeUp()
            capture("servers scrolled")
            closeSheet()
        }
        if tapIfVisible(app.buttons["vpn4tv.keys"], "the key button") {
            capture("keys")
            closeSheet()
        }
        if tapIfVisible(app.buttons["vpn4tv.addKey"], "Add a key") {
            capture("add key")
            app.swipeUp()
            capture("add key scrolled")
            closeSheet()
        }

        XCUIDevice.shared.orientation = .landscapeLeft
        capture("home landscape")
        XCUIDevice.shared.orientation = .portrait

        if !wasConnected {
            toggle(to: "disconnected")
            capture("home end")
        }
    }

    /// Puts the phone back as the tour found it: the server that was selected
    /// (TEST_RUNNER_VPN4TV_SERVER, its exact name; the tunnel comes up for it)
    /// and the tunnel down.
    func testRestore() throws {
        let server = ProcessInfo.processInfo.environment["VPN4TV_SERVER"] ?? ""
        launch()
        XCTAssertTrue(status.waitForExistence(timeout: 30), "no status on the home screen")
        print("VPN4TV-TEST found \(state())")
        // The selection lives with the running tunnel: up for a moment if needed.
        if !server.isEmpty, state() != "connected" {
            toggle(to: "connected")
            Thread.sleep(forTimeInterval: 3)
        }
        let selector = app.buttons["vpn4tv.servers"]
        if !server.isEmpty, state() == "connected", selector.waitForExistence(timeout: 10) {
            print("VPN4TV-TEST server before: \(selector.label)")
            if !(selector.label == server || selector.label.hasPrefix(server + ",")) {
                guard tapIfVisible(selector, "the server button") else { return }
                let row = app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", server, server + ",")).firstMatch
                // VPN4TV: the list opens scrolled to the selected server, in
                // sections by country: the wanted one may stand below it or
                // above it.
                let list = app.collectionViews.firstMatch
                for _ in 0 ..< 20 where !(row.exists && row.isHittable) {
                    list.swipeUp()
                }
                for _ in 0 ..< 20 where !(row.exists && row.isHittable) {
                    list.swipeDown()
                }
                guard tapIfVisible(row, server) else { return }
                Thread.sleep(forTimeInterval: 1.5)
                guard tapIfVisible(sheetCloseButton(), "the sheet's close button") else { return }
                Thread.sleep(forTimeInterval: 1)
            }
            print("VPN4TV-TEST server after: \(selector.label)")
        }
        if state() == "connected" {
            toggle(to: "disconnected")
        }
        print("VPN4TV-TEST status \(state())")
    }

    func testTabs() throws {
        launch()
        tab(1)
        capture("logs")
        tab(2)
        capture("settings")
        for page in 1 ... 4 {
            app.swipeUp()
            capture("settings \(page)")
        }
        for (english, russian) in screens {
            openSetting(english, russian)
        }
    }

    private func openSetting(_ english: String, _ russian: String) {
        tab(2)
        let list = app.collectionViews.firstMatch
        let predicate = NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@", english, russian)
        let row = list.buttons.matching(predicate).firstMatch
        for _ in 0 ..< 8 where !(row.exists && row.isHittable) {
            list.swipeUp()
        }
        guard row.exists, row.isHittable else {
            print("VPN4TV-TEST no row \(english)")
            for _ in 0 ..< 8 { list.swipeDown() }
            return
        }
        row.tap()
        capture("settings \(english.lowercased())")
        let back = app.navigationBars.buttons.element(boundBy: 0)
        if back.waitForExistence(timeout: 3) {
            back.tap()
        }
        for _ in 0 ..< 8 { list.swipeDown() }
    }

    func testDataNotice() throws {
        launch(["-vpn4tv.data_notice_shown", "NO"])
        let notice = app.buttons["vpn4tv.dataNotice.continue"]
        if notice.waitForExistence(timeout: 8) {
            capture("data notice")
            app.swipeUp()
            capture("data notice bottom")
            notice.tap()
        }
    }

    func testLargeText() throws {
        launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
        let notice = app.buttons["vpn4tv.dataNotice.continue"]
        if notice.waitForExistence(timeout: 4) {
            notice.tap()
        }
        _ = status.waitForExistence(timeout: 30)
        capture("large text home")
        app.swipeUp()
        capture("large text home scrolled")
        tab(2)
        capture("large text settings")
        tab(1)
        capture("large text logs")
        tab(0)
    }
}
