import AppKit
import Foundation
import Libbox
import Library
import MacLibrary

class StandaloneApplicationDelegate: ApplicationDelegate {
    func applicationWillFinishLaunching(_: Notification) {
        Variant.useSystemExtension = true
        #if DEBUG
            if WindowSnapshot.isOn { return }
        #endif
        LibboxSetXPCDialer(CommandXPCDialer.shared)
        // The bot's links open here: the Electron program takes them for itself
        // at each of its launches, and goes on doing so next to this one.
        if let link = URL(string: "vpn4tv://"), NSWorkspace.shared.urlForApplication(toOpen: link)?.path != Bundle.main.bundleURL.path {
            NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: "vpn4tv") { error in
                if let error { NSLog("vpn4tv:// links: \(error.localizedDescription)") }
            }
        }
        let replacement = SystemExtension.replaceAtLaunch()
        Task {
            await replacement.value
            UserServiceEndpointPublisher.shared.start()
        }
    }
}
