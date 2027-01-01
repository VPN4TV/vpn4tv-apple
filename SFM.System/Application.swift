import Library
import MacLibrary
import SwiftUI

@main
struct Application: App {
    @NSApplicationDelegateAdaptor private var appDelegate: StandaloneApplicationDelegate

    init() {
        // Before the scene is built: its menu depends on it.
        Variant.useSystemExtension = true
        #if DEBUG
            WindowSnapshot.prepare()
        #endif
    }

    var body: some Scene {
        MacApplication()
    }
}
