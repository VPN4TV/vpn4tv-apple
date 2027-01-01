@testable import Library
import XCTest

/// VPN4TV: the updates of the Mac variant from our site: which version counts
/// as newer, and what is read from the feed.
final class MacUpdateFeedTests: XCTestCase {
    private func feed(_ version: String, notes: String = #""notes": {"en": "Faster", "ru": "Быстрее"},"#) -> Data {
        Data(#"{"version": "\#(version)", \#(notes) "url": "https://example.com/VPN4TV.zip", "size": 12, "sha256": "ABCD", "page": "https://example.com"}"#.utf8)
    }

    func testVersionsAreComparedByNumbers() {
        XCTAssertTrue(MacUpdateFeed.isNewer("5.10.0", than: "5.9.3"))
        XCTAssertTrue(MacUpdateFeed.isNewer("6", than: "5.9.3"))
        XCTAssertTrue(MacUpdateFeed.isNewer("5.9.3.1", than: "5.9.3"))
        XCTAssertFalse(MacUpdateFeed.isNewer("5.9.3", than: "5.9.3"))
        XCTAssertFalse(MacUpdateFeed.isNewer("5.9", than: "5.9.0"))
        XCTAssertFalse(MacUpdateFeed.isNewer("5.9.2", than: "5.9.3"))
        // No version at all: never an update.
        XCTAssertFalse(MacUpdateFeed.isNewer("", than: "5.9.3"))
        XCTAssertFalse(MacUpdateFeed.isNewer("6.0-beta", than: "5.9.3"))
        XCTAssertFalse(MacUpdateFeed.isNewer("..", than: "5.9.3"))
    }

    func testOnlyANewerVersionIsOffered() throws {
        XCTAssertNil(try MacUpdateFeed.read(feed("5.9.3"), current: "5.9.3", languages: ["ru"]))
        XCTAssertNil(try MacUpdateFeed.read(feed("5.9.2"), current: "5.9.3", languages: ["ru"]))
        let info = try XCTUnwrap(MacUpdateFeed.read(feed("5.9.4"), current: "5.9.3", languages: ["ru"]))
        XCTAssertEqual(info.versionName, "5.9.4")
        XCTAssertEqual(info.fileSize, 12)
        XCTAssertEqual(info.sha256, "abcd")
        XCTAssertNotNil(try MacUpdateFeed.read(feed("5.9.3"), current: "5.9.3", force: true, languages: ["ru"]))
    }

    func testNotesInTheLanguageOfTheAppElseInEnglish() throws {
        XCTAssertEqual(try MacUpdateFeed.read(feed("6.0.0"), current: "5.9.3", languages: ["ru"])?.releaseNotes, "Быстрее")
        XCTAssertEqual(try MacUpdateFeed.read(feed("6.0.0"), current: "5.9.3", languages: ["fa"])?.releaseNotes, "Faster")
        XCTAssertNil(try MacUpdateFeed.read(feed("6.0.0", notes: ""), current: "5.9.3", languages: ["ru"])?.releaseNotes)
    }

    func testABrokenFeedIsAFailureNotAnUpdate() {
        XCTAssertThrowsError(try MacUpdateFeed.read(Data("<html>".utf8), current: "5.9.3", languages: ["ru"]))
        XCTAssertThrowsError(try MacUpdateFeed.read(Data(#"{"version": "6.0.0"}"#.utf8), current: "5.9.3", languages: ["ru"]))
    }

    /// What is not our app signed by our Developer ID is refused: an app of
    /// Apple's own under its real identifier, and a folder that is no app.
    func testOnlyOurSignatureIsTaken() {
        XCTAssertThrowsError(try MacUpdateInstaller.verify(URL(fileURLWithPath: "/System/Applications/Calculator.app"), identifier: "com.apple.calculator", team: "M2U4H9KLPY"))
        XCTAssertThrowsError(try MacUpdateInstaller.verify(URL(fileURLWithPath: "/usr"), identifier: "com.vpn4tv.client.standalone", team: "M2U4H9KLPY"))
    }
}
