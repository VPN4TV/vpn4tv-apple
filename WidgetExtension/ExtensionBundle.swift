import SwiftUI
import WidgetKit

@main
struct ExtensionBundle: WidgetBundle {
    var body: some Widget {
        // VPN4TV: the status widget (Home Screen, Lock Screen, StandBy) next
        // to the Control Center control, on the same intent.
        StatusWidget()
        ServiceToggleControl()
    }
}
