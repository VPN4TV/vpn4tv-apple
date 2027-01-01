import Library
import MacLibrary
import SwiftUI

@main
struct Application: App {
    @NSApplicationDelegateAdaptor private var appDelegate: ApplicationDelegate

    init() {
        #if DEBUG
            WindowSnapshot.prepare()
            // The pictures of the other variant, the one from our site.
            if UserDefaults.standard.bool(forKey: "vpn4tv.site") { Variant.useSystemExtension = true }
        #endif
        ScreenshotLocalization.applyIfNeeded()
    }

    var body: some Scene {
        MacApplication()
    }
}
