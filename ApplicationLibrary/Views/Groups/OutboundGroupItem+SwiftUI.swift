import Library
import SwiftUI

public extension OutboundGroupItem {
    /// VPN4TV: the app's own green, yellow and orange, readable as text in the
    /// light appearance too (the system's read 1.5–2.3:1 there).
    var delayColor: Color {
        switch urlTestDelay {
        case 0:
            return .gray
        case ..<800:
            return .vpn4tvSuccess
        case 800 ..< 1500:
            return .vpn4tvCaution
        default:
            return .vpn4tvSlow
        }
    }
}
