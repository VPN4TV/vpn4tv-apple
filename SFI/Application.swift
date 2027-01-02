import ApplicationLibrary
import Foundation
import Library
import SwiftUI

@main
struct Application: App {
    @UIApplicationDelegateAdaptor private var appDelegate: ApplicationDelegate
    @StateObject private var environments = ExtensionEnvironments()

    init() {
        Task { @MainActor in
            ImportedFontStore.shared.bootstrap()
        }
    }

    /// VPN4TV: the main window first: SwiftUI opens a new one of it for a
    /// link or a quick action no open window takes (MainView takes them all).
    /// The iPad's menu bar and keyboard shortcuts (VPN4TVCommands). From iOS
    /// 16.1 the log in a window of its own (VPN4TVLogWindow), from iOS 26 the
    /// app as Assistive Access shows it (VPN4TVAssistiveAccessView;
    /// UISupportsAssistiveAccess in Info.plist). Every scene shares the one
    /// ExtensionEnvironments: one tunnel, one command client, one log.
    var body: some Scene {
        WindowGroup {
            MainView()
                .vpn4tvAppearance()
                .vpn4tvReportsErrors(environments)
                .environmentObject(environments)
        }
        .commands {
            VPN4TVCommands()
        }
        if #available(iOS 16.1, *) {
            WindowGroup("Logs", id: VPN4TVLogWindow.id, for: VPN4TVLogWindow.self) { _ in
                VPN4TVLogWindowView()
                    .vpn4tvAppearance()
                    .vpn4tvReportsErrors(environments)
                    .environmentObject(environments)
            }
        }
        if #available(iOS 26.0, *) {
            AssistiveAccess {
                VPN4TVAssistiveAccessView()
                    .environmentObject(environments)
            }
        }
    }
}
