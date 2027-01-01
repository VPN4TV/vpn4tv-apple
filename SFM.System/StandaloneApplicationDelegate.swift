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
        let replacement = SystemExtension.replaceAtLaunch()
        Task {
            await replacement.value
            UserServiceEndpointPublisher.shared.start()
        }
    }
}
