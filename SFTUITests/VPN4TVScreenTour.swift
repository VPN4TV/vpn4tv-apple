import XCTest

// VPN4TV: a walk over the tvOS screens with the remote, for the design review
// against Apple's Human Interface Guidelines: a screenshot and the element tree
// of each screen, kept in the result bundle. Changes nothing but the tunnel's
// state (connected for the server list, disconnected at the end).
//   xcodebuild test -scheme SFT -only-testing:SFTUITests/VPN4TVScreenTour ...
@MainActor
final class VPN4TVScreenTour: VPN4TVDeviceTestCase {
    private var shot = 0

    private func capture(_ name: String) {
        shot += 1
        Thread.sleep(forTimeInterval: 1.2)
        let label = String(format: "%02d %@", shot, name)
        attachScreenshot(label)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = label + " tree"
        tree.lifetime = .keepAlways
        add(tree)
        report("shot \(label)")
    }

    private func press(_ button: XCUIRemote.Button, _ times: Int = 1) {
        for _ in 0 ..< times {
            XCUIRemote.shared.press(button)
            Thread.sleep(forTimeInterval: 0.4)
        }
    }

    func testTour() throws {
        continueAfterFailure = true
        let notice = app.buttons["vpn4tv.dataNotice.continue"]
        if notice.waitForExistence(timeout: 6) {
            capture("data notice")
            for _ in 0 ..< 8 where !notice.hasFocus {
                press(.down)
            }
            capture("data notice bottom")
            press(.select)
        }
        XCTAssertTrue(status.waitForExistence(timeout: 30))
        if state() != "disconnected" {
            try toggle(to: "disconnected", timeout: 30)
        }
        capture("home disconnected")

        try toggle(to: "connected", timeout: 45)
        Thread.sleep(forTimeInterval: 2)
        capture("home connected")
        press(.down)
        capture("home connected focus down 1")
        press(.down)
        capture("home connected focus down 2")
        press(.up, 2)

        // The tab bar is above the content.
        press(.up, 4)
        capture("tab bar")
        press(.right)
        capture("logs tab")
        press(.right)
        capture("settings tab")
        press(.down)
        capture("settings 1")
        for page in 2 ... 8 {
            press(.down, 5)
            capture("settings \(page)")
        }
        press(.up, 60)
        press(.left, 2)
        press(.down)
        try toggle(to: "disconnected", timeout: 30)
        capture("home end")
    }

    /// The element labelled `label` (a button, a cell or anything), whichever exists.
    private func element(_ label: String) -> XCUIElement {
        let predicate = NSPredicate(format: "label BEGINSWITH %@", label)
        for query in [app.buttons, app.cells, app.staticTexts] {
            let match = query.matching(predicate).firstMatch
            if match.exists { return match }
        }
        return app.descendants(matching: .any).matching(predicate).firstMatch
    }

    /// The label of whatever has the focus now ("" when nothing has it).
    private func focusedLabel() -> String {
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        return focused.exists ? focused.label : ""
    }

    /// Moves the focus with `direction` until an element labelled `label` has
    /// it, opens it, takes the shot and goes back with Menu.
    private func open(_ label: String, _ name: String, _ direction: XCUIRemote.Button = .down, back: Bool = true) {
        for _ in 0 ..< 30 where !focusedLabel().hasPrefix(label) {
            press(direction)
        }
        guard focusedLabel().hasPrefix(label) else {
            report("focus never reached \(label) (last: \(focusedLabel()))")
            return
        }
        press(.select)
        capture(name)
        if back {
            press(.menu)
            Thread.sleep(forTimeInterval: 1)
        }
    }

    func testTourDetails() throws {
        continueAfterFailure = true
        app.terminate()
        // The data notice once more for this launch only (argument domain), the
        // stored flag stays.
        app.launchArguments += ["-vpn4tv.data_notice_shown", "NO"]
        app.launch()
        let notice = app.buttons["vpn4tv.dataNotice.continue"]
        if notice.waitForExistence(timeout: 8) {
            capture("data notice")
            report("data notice continue focused: \(notice.hasFocus)")
            open("Политика конфиденциальности", "data notice policy code", .left)
            for _ in 0 ..< 4 where !notice.hasFocus {
                press(.right)
            }
            capture("data notice after the code")
            press(.select)
        } else {
            report("no data notice")
        }
        XCTAssertTrue(status.waitForExistence(timeout: 30))
        if state() != "disconnected" {
            try toggle(to: "disconnected", timeout: 30)
        }
        try toggle(to: "connected", timeout: 45)
        Thread.sleep(forTimeInterval: 2)
        open("US", "servers")
        open("VPN4TV Premium", "subscriptions", .up)
        open("Добавить ключ через Telegram", "onboarding", .down)
        try toggle(to: "disconnected", timeout: 30)

        press(.up, 6)
        press(.right, 2)
        press(.down)
        for (label, name) in [("Приложение", "settings app"), ("Автоподключение", "settings on demand"),
                              ("Импорт по локальной сети", "settings lan import"), ("Ядро", "settings core"),
                              ("Диагностика", "settings diagnostics"), ("Данные и конфиденциальность", "settings data and privacy"),
                              ("Лицензии", "settings licenses")]
        {
            open(label, name)
        }
        press(.up, 60)
        press(.left, 2)
    }

    /// The tab bar's item for `title`, focused and so selected.
    private func selectTab(_ title: String) -> Bool {
        let tab = app.tabBars.buttons[title]
        for _ in 0 ..< 8 where !tab.exists || !tab.hasFocus {
            if app.tabBars.buttons.allElementsBoundByIndex.contains(where: { $0.hasFocus }) {
                press(.right)
            } else {
                press(.menu)
            }
        }
        report("tab \(title): exists \(tab.exists), focused \(tab.hasFocus)")
        return tab.hasFocus
    }

    func testTourSettings() throws {
        continueAfterFailure = true
        XCTAssertTrue(status.waitForExistence(timeout: 30))
        guard selectTab("Настройки") else { return }
        press(.down)
        for (label, name) in [("Приложение", "settings app"), ("Автоподключение", "settings on demand"),
                              ("Импорт по локальной сети", "settings lan import"), ("Ядро", "settings core"),
                              ("Диагностика", "settings diagnostics"), ("Данные и конфиденциальность", "settings data and privacy"),
                              ("Лицензии", "settings licenses")]
        {
            open(label, name, back: label != "Лицензии")
        }
        // The licenses scroll: the last ones.
        press(.down, 12)
        capture("settings licenses end")
        press(.menu)
        _ = selectTab("Журнал")
        capture("logs controls")
        _ = selectTab("Главная")
    }
}
