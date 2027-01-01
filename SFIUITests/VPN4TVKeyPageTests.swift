#if targetEnvironment(simulator)
    import XCTest

    // VPN4TV: the add-key page on one screen after another (KeyPageLayout): all
    // four terms, the ways to add one's own key and the code are in sight without
    // scrolling where the screen has the room, and the pictures are kept. Prices
    // are made up (StoreBilling.samplePlans). The language, the text size and
    // whether the page must fit come from the runner's environment:
    //   ~/vpn4tv-tools/apple-tests/key-page/run.sh
    @MainActor
    final class VPN4TVKeyPageTests: XCTestCase {
        private let app = XCUIApplication()
        private let env = ProcessInfo.processInfo.environment

        override func setUpWithError() throws {
            continueAfterFailure = true
        }

        override func tearDownWithError() throws {
            XCUIDevice.shared.orientation = .portrait
        }

        private func launch(language: String? = nil, locale: String? = nil, text: String? = nil) {
            app.launchArguments = ["-vpn4tv.ui_tests", "YES", "-vpn4tv.sample_plans", "YES", "-vpn4tv.data_notice_shown", "YES",
                                   "-AppleLanguages", "(\(language ?? env["KEY_PAGE_LANGUAGE"] ?? "ru"))",
                                   "-AppleLocale", locale ?? env["KEY_PAGE_LOCALE"] ?? "ru_RU"]
            if let size = text ?? env["KEY_PAGE_TEXT"] {
                app.launchArguments += ["-UIPreferredContentSizeCategoryName", size]
            }
            app.launch()
        }

        private func capture(_ name: String) {
            let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            image.name = name
            image.lifetime = .keepAlways
            add(image)
        }

        private var terms: [XCUIElement] {
            ["p1y", "p6m", "p1m", "p1w"].map { app.buttons["vpn4tv.plan.\($0)"] }
        }

        private var ways: [XCUIElement] {
            [app.buttons["vpn4tv.openTelegram"], app.buttons["vpn4tv.pasteKey"]]
        }

        /// Where the things of the page stand, for the log.
        private func describe(_ name: String) {
            let room = app.windows.firstMatch.frame
            let names = ["plan.p1y", "plan.p6m", "plan.p1m", "plan.p1w", "openTelegram", "pasteKey", "otherDevice", "restore"]
            let places = names.map { name -> String in
                let element = app.buttons["vpn4tv.\(name)"]
                guard element.exists else { return "\(name) none" }
                let f = element.frame
                return "\(name) x\(Int(f.minX))-\(Int(f.maxX)) y\(Int(f.minY))-\(Int(f.maxY))\(element.isHittable ? "" : " HIDDEN")"
            }
            print("VPN4TV-TEST \(name): \(Int(room.width))x\(Int(room.height)) | \(places.joined(separator: " | "))")
        }

        private func inSight(_ elements: [XCUIElement]) -> Bool {
            let room = app.windows.firstMatch.frame
            return elements.allSatisfy { $0.exists && $0.isHittable && $0.frame.maxY <= room.maxY && $0.frame.minY >= room.minY }
        }

        /// The same page in every language of the app, right to left included,
        /// and with larger text, where it may scroll but must lose nothing.
        func testLanguagesAndText() {
            let languages = [("en", "en_US"), ("es", "es_419"), ("pt-BR", "pt_BR"), ("pt-PT", "pt_PT"), ("uk", "uk_UA"),
                             ("fa", "fa_IR"), ("ar", "ar_SA"), ("zh-Hans", "zh_CN"), ("zh-Hant", "zh_TW")]
            for (language, locale) in languages {
                launch(language: language, locale: locale)
                XCTAssertTrue(terms[0].waitForExistence(timeout: 20), "no prices on the page in \(language)")
                Thread.sleep(forTimeInterval: 1)
                capture("language \(language)")
                describe(language)
                XCTAssertTrue(inSight(terms + ways), "not everything is in sight without scrolling in \(language)")
            }
            for (name, size) in [("large", "UICTContentSizeCategoryXXXL"), ("largest", "UICTContentSizeCategoryAccessibilityXL")] {
                launch(language: "ru", locale: "ru_RU", text: size)
                XCTAssertTrue(terms[0].waitForExistence(timeout: 20), "no prices on the page with \(name) text")
                Thread.sleep(forTimeInterval: 1)
                capture("text \(name) 1")
                let other = app.buttons["vpn4tv.otherDevice"]
                for _ in 0 ..< 6 where !other.isHittable {
                    app.swipeUp()
                }
                XCTAssertTrue(other.isHittable, "the end of the page is not reached with \(name) text")
                Thread.sleep(forTimeInterval: 0.5)
                capture("text \(name) 2")
            }
        }

        func testThePage() {
            let mustFit = env["KEY_PAGE_FITS"] != "NO"
            launch()
            XCTAssertTrue(terms[0].waitForExistence(timeout: 30), "no prices on the page")
            Thread.sleep(forTimeInterval: 1.5)
            capture("1 upright")
            describe("upright")
            if mustFit {
                XCTAssertTrue(inSight(terms + ways), "not everything is in sight without scrolling")
            }
            let other = app.buttons["vpn4tv.otherDevice"]
            if other.exists {
                if !other.isHittable { app.swipeUp() }
                other.tap()
                Thread.sleep(forTimeInterval: 1.2)
                capture("2 the code")
                XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "\\d \\d{3} \\d{3} \\d{3}")).firstMatch.exists, "no code")
                // Beside it: the popover goes, the page stays.
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
                Thread.sleep(forTimeInterval: 1)
                XCTAssertTrue(terms[0].exists, "the page went with the code")
            }
            XCUIDevice.shared.orientation = .landscapeLeft
            Thread.sleep(forTimeInterval: 2)
            capture("3 on its side")
            describe("on its side")
            XCTAssertTrue(terms[0].exists && ways[0].exists, "a part of the page is gone on its side")
            if other.exists {
                if !other.isHittable { app.swipeUp() }
                other.tap()
                Thread.sleep(forTimeInterval: 1.2)
                capture("4 the code on its side")
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.05)).tap()
                Thread.sleep(forTimeInterval: 1)
            }
            XCUIDevice.shared.orientation = .portrait
            Thread.sleep(forTimeInterval: 2)
            capture("5 upright again")
            XCTAssertTrue(terms[0].exists && ways[0].exists, "a part of the page is gone after the turn")
        }
    }
#endif
