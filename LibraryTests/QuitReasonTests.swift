#if os(macOS)
    import CoreServices
    @testable import Library
    import XCTest

    final class QuitReasonTests: XCTestCase {
        private func quit(_ reason: OSType?) -> NSAppleEventDescriptor {
            let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEQuitApplication), targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            if let reason { event.setAttribute(NSAppleEventDescriptor(enumCode: reason), forKeyword: AEKeyword(kAEQuitReason)) }
            return event
        }

        func testOnlyTheEndOfTheSessionKeepsTheVPN() {
            XCTAssertFalse(QuitReason.isEndOfSession(nil), "from the menu: no event at all")
            XCTAssertFalse(QuitReason.isEndOfSession(quit(nil)), "from the Dock: an event without a reason")
            XCTAssertFalse(QuitReason.isEndOfSession(quit(kAEQuitAll)))
            for reason in [kAELogOut, kAEReallyLogOut, kAERestart, kAEShutDown] { XCTAssertTrue(QuitReason.isEndOfSession(quit(reason))) }
        }
    }
#endif
