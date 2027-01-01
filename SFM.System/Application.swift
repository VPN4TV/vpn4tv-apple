import Library
import MacLibrary
import SwiftUI

@main
struct Application: App {
    @NSApplicationDelegateAdaptor private var appDelegate: StandaloneApplicationDelegate

    init() {
        #if DEBUG
            WindowSnapshot.prepare()
        #endif
    }

    var body: some Scene {
        MacApplication()
    }
}
