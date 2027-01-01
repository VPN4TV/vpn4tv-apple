#if targetEnvironment(simulator)
    import XCTest

    // VPN4TV: a key that comes by a link, and the add-key window with the App
    // Store's prices: the window must not open over a key on its way, nor stay
    // over one that has come: a person who has paid already would be offered to
    // pay again. Only in a simulator, which holds nobody's keys: every walk
    // begins with a fresh install, the key comes from a stand-in on the Mac.
    //   ~/vpn4tv-tools/apple-tests/link-key/run.sh
    @MainActor
    final class VPN4TVLinkKeyTests: XCTestCase {
        private let app = XCUIApplication()

        override func setUpWithError() throws {
            continueAfterFailure = true
        }

        /// The stand-in's pages: /key-slow gives a key after some seconds,
        /// /key-gone says that there is none. (A name of four letters looks
        /// like the address of the local network import, which the app turns
        /// down: LanImportServer.isPageAddress.)
        private func open(_ page: String) {
            let wrapped = Data("http://127.0.0.1:18980/\(page)".utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
            open(link: "vpn4tv://\(wrapped)")
        }

        private func open(link: String) {
            XCUIDevice.shared.system.open(URL(string: link)!)
            // iOS may ask first, as it does after a tap in the browser, in
            // the simulator's own language.
            let ask = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons
                .matching(NSPredicate(format: "label IN %@", ["Open", "Abrir", "Открыть"])).firstMatch
            if ask.waitForExistence(timeout: 1.5) {
                ask.tap()
            }
        }

        private func launch(noticeRead: Bool) {
            app.launchArguments = ["-vpn4tv.ui_tests", "YES", "-vpn4tv.sample_plans", "YES", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
            if noticeRead {
                app.launchArguments += ["-vpn4tv.data_notice_shown", "YES"]
            }
            app.launch()
        }

        private func acceptNotice() {
            let go = app.buttons["vpn4tv.dataNotice.continue"]
            XCTAssertTrue(go.waitForExistence(timeout: 20), "no data notice on a fresh install")
            go.tap()
        }

        /// The add-key window, by its name in the bar.
        private var window: XCUIElement {
            app.navigationBars["Buy or Add a Key"]
        }

        /// Home with the key in it and nothing over it.
        private var homeWithKey: Bool {
            let key = app.buttons["vpn4tv.keys"]
            return key.exists && key.isHittable
        }

        private var saysWhy: Bool {
            app.alerts.staticTexts["Couldn't Add the Key"].exists
        }

        private func wait(_ seconds: TimeInterval, until done: () -> Bool) -> Bool {
            let end = Date(timeIntervalSinceNow: seconds)
            while Date() < end {
                if done() { return true }
                Thread.sleep(forTimeInterval: 0.2)
            }
            return done()
        }

        private func capture(_ name: String) {
            let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            image.name = name
            image.lifetime = .keepAlways
            add(image)
            print("VPN4TV-TEST \(name): window \(window.exists), key on Home \(homeWithKey), alert \(app.alerts.firstMatch.exists)")
        }

        /// A customer of the bot with a new phone: the app installed, «Import
        /// the subscription» pressed on the page, Continue on the notice.
        func testLinkBeforeTheNotice() {
            launch(noticeRead: false)
            open("key-slow")
            acceptNotice()
            var windowSeen = false
            let came = wait(20) {
                windowSeen = windowSeen || window.exists
                return homeWithKey
            }
            capture("the key came")
            XCTAssertTrue(came, "the key is not on Home, or something stands over it")
            XCTAssertFalse(windowSeen, "the prices opened over a key on its way")
            // And none comes later.
            XCTAssertFalse(window.waitForExistence(timeout: 4), "the prices opened over the key that came")
            capture("a moment later")
        }

        /// The window stood open when the link came: «Key added!», and it goes.
        func testLinkWithTheWindowOpen() {
            launch(noticeRead: true)
            XCTAssertTrue(window.waitForExistence(timeout: 20), "without a key the window opens by itself")
            open("key-slow")
            Thread.sleep(forTimeInterval: 2)
            capture("the key on its way")
            XCTAssertTrue(wait(20) { homeWithKey && !window.exists }, "the window stays over the key that came")
            capture("the key came")
        }

        /// A link whose server gives no key: the person is told, whether the
        /// window is open or not.
        func testBadLinkWithTheWindowOpen() {
            launch(noticeRead: true)
            XCTAssertTrue(window.waitForExistence(timeout: 20), "without a key the window opens by itself")
            open("key-gone")
            XCTAssertTrue(wait(20) { saysWhy }, "nothing says that the key was not added")
            // For as long as the person reads it: on a fresh install the
            // window that opened by itself took the alert away in a second.
            Thread.sleep(forTimeInterval: 4)
            capture("a link without a key")
            XCTAssertTrue(saysWhy, "the reason went away by itself")
        }

        func testBadLinkBeforeTheNotice() {
            launch(noticeRead: false)
            open("key-gone")
            acceptNotice()
            XCTAssertTrue(wait(20) { saysWhy }, "nothing says that the key was not added")
            // For as long as the person reads it: on a fresh install the
            // window that opened by itself took the alert away in a second.
            Thread.sleep(forTimeInterval: 4)
            capture("a link without a key")
            XCTAssertTrue(saysWhy, "the reason went away by itself")
        }

        /// The link starts the app, which was closed without a key.
        func testLinkStartsTheApp() {
            launch(noticeRead: false)
            acceptNotice()
            XCTAssertTrue(window.waitForExistence(timeout: 20), "without a key the window opens by itself")
            app.terminate()
            open("key-slow")
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
            Thread.sleep(forTimeInterval: 2)
            capture("started by the link")
            XCTAssertTrue(wait(20) { homeWithKey && !window.exists }, "the key is not on Home, or something stands over it")
            XCTAssertFalse(window.waitForExistence(timeout: 4), "the prices opened over the key that came")
            capture("the key came")
        }

        /// A link of sing-box's own kind, as other services give: the app asks
        /// first, and nothing takes the question away.
        func testQuestionBeforeTheNotice() {
            launch(noticeRead: false)
            open(link: "sing-box://import-remote-profile?url=http%3A%2F%2F127.0.0.1%3A18980%2Fkey-fast#Test%20key")
            acceptNotice()
            let question = app.alerts.firstMatch
            XCTAssertTrue(question.waitForExistence(timeout: 20), "the app does not ask about the key")
            Thread.sleep(forTimeInterval: 4)
            capture("the question")
            XCTAssertTrue(question.exists, "the question went away by itself")
        }

        /// Somebody who has a key and no link: «Paste» is on the page with the
        /// prices, and a key pasted there is one like any other.
        func testOnesOwnKey() {
            launch(noticeRead: true)
            XCTAssertTrue(window.waitForExistence(timeout: 20), "without a key the window opens by itself")
            let paste = app.buttons["vpn4tv.pasteKey"]
            XCTAssertTrue(wait(10) { paste.exists && paste.isHittable }, "no way to paste a key in sight")
            paste.tap()
            let field = app.textViews.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 10), "no field to paste into")
            field.tap()
            field.typeText("http://127.0.0.1:18980/key-fast")
            capture("one's own key")
            let add = app.buttons["Add"]
            XCTAssertTrue(wait(5) { add.exists && add.isEnabled })
            add.tap()
            XCTAssertTrue(wait(20) { homeWithKey && !window.exists }, "the key is not on Home, or something stands over it")
            capture("the key came")
        }

        /// The code for another device popped up over the page when the key
        /// came: both go.
        func testKeyComesOverTheCode() {
            launch(noticeRead: true)
            let other = app.buttons["vpn4tv.otherDevice"]
            XCTAssertTrue(wait(20) { other.exists && other.isHittable }, "no button for Telegram on another device")
            other.tap()
            XCTAssertTrue(app.buttons["Copy Code"].waitForExistence(timeout: 5), "the code did not pop up")
            capture("the code")
            open("key-slow")
            XCTAssertTrue(wait(25) { homeWithKey && !window.exists }, "the code or the page stays over the key that came")
            capture("the key came")
        }

        /// Without a link the window still opens by itself on a fresh install.
        func testNoLink() {
            launch(noticeRead: false)
            acceptNotice()
            XCTAssertTrue(window.waitForExistence(timeout: 20), "without a key the window opens by itself")
            Thread.sleep(forTimeInterval: 4)
            capture("no link")
            XCTAssertTrue(window.exists, "the window closed without a key")
        }
    }
#endif
