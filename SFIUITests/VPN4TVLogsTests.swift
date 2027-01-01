#if targetEnvironment(simulator)
    import XCTest

    // VPN4TV: the iPhone's Logs: every button of its bar in sight with the page's
    // title whole, and Send to support, which answers in an alert:
    //   CLASS=VPN4TVLogsTests TEST=testTheBar ~/vpn4tv-tools/apple-tests/key-page/run.sh shoot iPhone-SE-3rd-generation
    @MainActor
    final class VPN4TVLogsTests: XCTestCase {
        private let app = XCUIApplication()
        private let env = ProcessInfo.processInfo.environment

        private func capture(_ name: String) {
            let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            image.name = name
            image.lifetime = .keepAlways
            add(image)
        }

        func testTheBar() {
            continueAfterFailure = true
            app.launchArguments = ["-vpn4tv.ui_tests", "YES", "-vpn4tv.data_notice_shown", "YES",
                                   "-AppleLanguages", "(\(env["KEY_PAGE_LANGUAGE"] ?? "ru"))", "-AppleLocale", env["KEY_PAGE_LOCALE"] ?? "ru_RU"]
            app.launch()
            let tab = app.tabBars.buttons.element(boundBy: 1)
            XCTAssertTrue(tab.waitForExistence(timeout: 20))
            tab.tap()
            Thread.sleep(forTimeInterval: 2)
            capture("logs")
            let room = app.windows.firstMatch.frame
            let bar = app.navigationBars.firstMatch
            for button in bar.buttons.allElementsBoundByIndex {
                let f = button.frame
                print("VPN4TV-TEST \(button.label): x\(Int(f.minX))-\(Int(f.maxX)) y\(Int(f.minY))-\(Int(f.maxY))\(button.isHittable ? "" : " HIDDEN")")
                XCTAssertTrue(f.minX >= room.minX && f.maxX <= room.maxX, "\(button.label) is off the screen")
            }
            let title = bar.staticTexts.firstMatch
            print("VPN4TV-TEST title: \(title.exists ? "\(title.label) \(title.frame)" : "none") of \(room.size)")
            guard env["LOGS_SEND"] != nil else { return }
            let send = bar.buttons["Отправить в поддержку"]
            XCTAssertTrue(send.exists, "no Send to support in the bar")
            send.tap()
            XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 40), "no answer")
            capture("answer")
            print("VPN4TV-TEST answer: \(app.alerts.firstMatch.staticTexts.allElementsBoundByIndex.map(\.label)) \(app.alerts.firstMatch.buttons.allElementsBoundByIndex.map(\.label))")
        }
    }
#endif
