import SwiftUI

/// VPN4TV: how the add-key page stands in the room it has: its two parts (buy a
/// key, bring one's own) one under the other or side by side, the QR on the
/// page or behind a button. The room decides, not the device (HIG, layout;
/// designing for iPhone Duo: «avoid fixed widths and display-specific
/// dependencies»): a phone upright or on its side, an iPhone Duo closed or
/// open, an iPad's sheet or a narrow window of it, the Mac's sheet. On a partly
/// folded iPhone Duo the system moves the sheet off the fold, and the page is
/// left with the room of one side.
struct KeyPageLayout: Equatable {
    /// The two parts side by side, each scrolling on its own when it must.
    let isSideBySide: Bool
    /// The QR and the code for Telegram on another device stand on the page;
    /// where there is no room for them, a button shows them.
    let showsCode: Bool
    /// «Open Telegram» and «Paste a Key» in one row.
    let hasButtonsInRow: Bool
    /// A low screen: everything a little closer, so that a small phone shows
    /// the page without scrolling.
    let isTight: Bool
    /// The room is low as well as wide (a phone on its side): what pops up
    /// must be wide rather than tall.
    let isLow: Bool
    /// From the edges of the room to the content.
    let margin: CGFloat

    /// `isLargeText`: one of the accessibility text sizes, which need the whole
    /// width for a line.
    init(room: CGSize, isLargeText: Bool) {
        let isWide = room.width >= 640 && !isLargeText
        isSideBySide = isWide && room.width > room.height
        isLow = room.height < 430
        showsCode = isWide && !(isSideBySide && isLow)
        margin = isSideBySide ? 20 : isWide ? 60 : 16
        let part = isSideBySide ? room.width / 2 - margin - Self.gap / 2 : room.width - 2 * margin
        hasButtonsInRow = part >= 430 && !isLargeText
        isTight = !isSideBySide && room.height < 600
    }

    /// Between the two parts side by side.
    static let gap: CGFloat = 24

    /// Between the rows of a part.
    var spacing: CGFloat { isTight ? 8 : 10 }
}
