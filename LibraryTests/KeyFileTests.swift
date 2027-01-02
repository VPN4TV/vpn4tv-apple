@testable import Library
import XCTest

/// VPN4TV: a key from a file (KeyFile).
final class KeyFileTests: XCTestCase {
    private let conf = """
    [Interface]
    PrivateKey = YAnz5TF+lXXJte14tji3zlMNq+hd2rYUIgJBgB3fBmk=
    Address = 10.66.0.2/32

    [Peer]
    PublicKey = xTIBA5rboUvnH4htodjb6e697QjLERt1NAB4mZqp8Dg=
    AllowedIPs = 0.0.0.0/0
    Endpoint = 192.0.2.10:51820
    """

    func testAConfTakesTheNameOfItsFileAndIsAKey() throws {
        let read = try KeyFile.read(Data(conf.utf8), named: "office")
        XCTAssertEqual(read.name, "office")
        XCTAssertEqual(ManualImporter.preview(read.key), .servers(1))
    }

    func testAListOfLinksHasNoNameOfItsOwn() throws {
        let read = try KeyFile.read(Data("trojan://secret@192.0.2.7:443#DE1\n".utf8), named: "links")
        XCTAssertNil(read.name)
        XCTAssertEqual(ManualImporter.preview(read.key), .servers(1))
    }

    func testWhatNotepadSaves() throws {
        let wide = try XCTUnwrap(conf.data(using: .utf16))
        XCTAssertEqual(try KeyFile.read(wide, named: "office").name, "office")
    }

    func testKinds() {
        XCTAssertTrue(KeyFile.isOne(URL(fileURLWithPath: "/tmp/A.CONF")))
        XCTAssertTrue(KeyFile.isOne(URL(fileURLWithPath: "/tmp/a.vpn")))
        XCTAssertFalse(KeyFile.isOne(URL(fileURLWithPath: "/tmp/a.png")))
        XCTAssertFalse(KeyFile.isOne(URL(string: "https://example.com/a.conf")!))
    }

    func testAFileFromTheDisk() throws {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).conf")
        try Data(conf.utf8).write(to: place)
        defer { try? FileManager.default.removeItem(at: place) }
        XCTAssertEqual(try KeyFile.read(place).name, place.deletingPathExtension().lastPathComponent)
    }

    /// The links the Info.plists name are those the importer takes.
    func testEveryLinkOfTheSystemIsOneOfOurs() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for app in ["SFI", "SFM"] {
            let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: root.appendingPathComponent("\(app)/Info.plist")), format: nil) as? [String: Any]
            let types = try XCTUnwrap(plist?["CFBundleURLTypes"] as? [[String: Any]])
            let named = Set(types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] })
            XCTAssertEqual(named.subtracting(["sing-box"]), ProxyURIImporter.schemes, app)
        }
    }
}
