@testable import Library
import XCTest

/// VPN4TV: what a pasted or shared text holds before it is added: the paste
/// screen's check as it is typed (ManualImporter.preview, ProxyParser) and the
/// share extension's light one (VPN4TVShareInbox), which also finds a key
/// inside a whole message.
final class SharedKeyTests: XCTestCase {
    private let vless = "vless://uuid@host:443?security=reality&pbk=Xj9-3kQw7Z_aB1cD2eF3gH4iJ5kL6mN7oP8qR9sT0uV#A"
    private let vless2 = "vless://uuid@host2:443?security=reality&pbk=Xj9-3kQw7Z_aB1cD2eF3gH4iJ5kL6mN7oP8qR9sT0uV#B"

    private func vpn4tvLink(_ payload: String) -> String {
        "vpn4tv://" + Data(payload.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    func testPreviewAsTheImportReadsIt() {
        XCTAssertEqual(ManualImporter.preview(" \n "), .empty)
        XCTAssertEqual(ManualImporter.preview(vless), .servers(1))
        XCTAssertEqual(ManualImporter.preview("\(vless)\n\n\(vless2)\n"), .servers(2))
        XCTAssertEqual(ManualImporter.preview("https://sub.example.com/abc?x=1"), .link("sub.example.com"))
        XCTAssertEqual(ManualImporter.preview(vpn4tvLink("https://sub.example.com/k")), .link("sub.example.com"))
        XCTAssertEqual(ManualImporter.preview(Data("\(vless)\n\(vless2)".utf8).base64EncodedString()), .servers(2))
        XCTAssertEqual(ManualImporter.preview("hello world"), .notAKey)
        XCTAssertEqual(ManualImporter.preview("Ваш ключ: \(vless)"), .notAKey)
    }

    func testLightSummary() {
        XCTAssertEqual(VPN4TVShareInbox.summary(of: vless), .servers(1))
        XCTAssertEqual(VPN4TVShareInbox.summary(of: "\(vless)\nss://abc@host:1#C"), .servers(2))
        XCTAssertEqual(VPN4TVShareInbox.summary(of: "HTTPS://sub.example.com/abc"), .link("sub.example.com"))
        XCTAssertEqual(VPN4TVShareInbox.summary(of: vpn4tvLink(vless)), .servers(1))
        XCTAssertEqual(VPN4TVShareInbox.summary(of: Data(vless.utf8).base64EncodedString()), .key)
        XCTAssertEqual(VPN4TVShareInbox.summary(of: #"{"outbounds": []}"#), .key)
        XCTAssertEqual(VPN4TVShareInbox.summary(of: "[Interface]\nPrivateKey = x"), .key)
        XCTAssertEqual(VPN4TVShareInbox.summary(of: "Привет"), .notAKey)
        XCTAssertEqual(VPN4TVShareInbox.summary(of: ""), .notAKey)
    }

    /// The text as it is when it is a key; else the keys inside a message.
    func testKeyInsideAMessage() {
        let clean = VPN4TVShareInbox.keyText(in: "  \(vless)\n")
        XCTAssertEqual(clean.text, vless)
        XCTAssertEqual(clean.summary, .servers(1))

        let message = VPN4TVShareInbox.keyText(in: "Ваш ключ: «\(vless)». Ссылка: https://sub.example.com/k, \(vless)")
        XCTAssertEqual(message.text, "\(vless)\nhttps://sub.example.com/k")
        XCTAssertEqual(message.summary, .link("sub.example.com"))

        let none = VPN4TVShareInbox.keyText(in: "Привет, как дела?")
        XCTAssertEqual(none.text, "Привет, как дела?")
        XCTAssertEqual(none.summary, .notAKey)

        // A message and its link as two items: the link once, alone, so the
        // import updates the key that has it instead of adding a copy.
        let shared = VPN4TVShareInbox.keyText(in: "Ваш ключ: https://sub.example.com/k\nhttps://sub.example.com/k")
        XCTAssertEqual(shared.text, "https://sub.example.com/k")

        // A key's name may hold spaces: a key line stays whole.
        XCTAssertEqual(VPN4TVShareInbox.keyText(in: "Ключи:\n\(vless) 1\n• \(vless2)").text, "\(vless) 1\n\(vless2)")
    }

    /// A whole configuration goes as it is, the links inside it untouched.
    func testConfigurationAsItIs() {
        let json = """
        {
          "outbounds": [{"type": "vless", "server": "host"}],
          "dns": {"servers": [{"address": "https://8.8.8.8/dns-query"}]}
        }
        """
        let found = VPN4TVShareInbox.keyText(in: json)
        XCTAssertEqual(found.text, json)
        XCTAssertEqual(found.summary, .key)
        let blob = Data("\(vless)\n\(vless2)".utf8).base64EncodedString()
        XCTAssertEqual(VPN4TVShareInbox.keyText(in: " \(blob) ").text, blob)
    }
}

/// VPN4TV: the keys the share extension keeps for the app (VPN4TVShareInbox):
/// in the order they came, the same key once, gone once the app has tried it.
final class ShareInboxTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ShareInboxTests-\(UUID().uuidString)", isDirectory: true)
        VPN4TVShareInbox.testDirectory = folder
    }

    override func tearDownWithError() throws {
        VPN4TVShareInbox.testDirectory = nil
        try? FileManager.default.removeItem(at: folder)
    }

    func testKeptInOrderOnceThenRemoved() {
        XCTAssertFalse(VPN4TVShareInbox.hasPending)
        XCTAssertTrue(VPN4TVShareInbox.save("  https://sub.example.com/a \n"))
        Thread.sleep(forTimeInterval: 0.01)
        XCTAssertTrue(VPN4TVShareInbox.save("vless://uuid@host:443?security=reality#B"))
        XCTAssertTrue(VPN4TVShareInbox.save("https://sub.example.com/a"))
        XCTAssertFalse(VPN4TVShareInbox.save("   "))
        let pending = VPN4TVShareInbox.pending()
        XCTAssertEqual(pending.map(\.text), ["https://sub.example.com/a", "vless://uuid@host:443?security=reality#B"])
        VPN4TVShareInbox.remove(pending[0])
        XCTAssertEqual(VPN4TVShareInbox.pending().map(\.text), ["vless://uuid@host:443?security=reality#B"])
        VPN4TVShareInbox.remove(pending[1])
        XCTAssertFalse(VPN4TVShareInbox.hasPending)
    }
}
