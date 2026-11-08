import ApplicationLibrary
import NetworkExtension
import SwiftUI
import UIKit

// VPN4TV: the iPad's menu bar and keyboard shortcuts (HIG, the menu bar ›
// iPadOS; keyboards): «Подключение» (Connect or Disconnect ⌘K, Update key ⌘R,
// Servers…, Keys…, Test latency) after the View menu, the three tabs at the
// top of the View menu (⌘1–⌘3), the app's own Settings… (⌘,) in the app menu
// with the app's page in the system Settings under it, and Find in Log… (⌘F)
// in the Edit menu. ⌘K and ⌘R are in no standard shortcut of Apple's table;
// ⌘, and ⌘F do what the table says they do. The items are plain text: the
// iPadOS 27 menu bar shows no symbols for actions. The same commands appear in
// the list of shortcuts a hardware keyboard shows on the iPhone. They act on
// the focused window: its MainView publishes what it can do
// (VPN4TVWindowCommands), the log's own window its search; Connect and the
// rest go to that window's Home (VPN4TVHomeRouter), so the VPN permission, Add
// Key without a key and the Siri suggestions are as when Home's own button is
// pressed. Dimmed, not hidden, when not possible (HIG, the menu bar: always
// show the same items).
struct VPN4TVCommands: Commands {
    @FocusedValue(\.vpn4tvWindowCommands) private var window
    @FocusedValue(\.vpn4tvLogSearch) private var logSearch

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            // HIG, settings: people open an app's settings with ⌘,; the
            // app's page in the system Settings (language, notifications)
            // stays one item below.
            Button("Settings…") {
                window?.perform(.page(.settings))
            }
            .keyboardShortcut(",", modifiers: .command)
            .disabled(window == nil)
            Button("VPN4TV in System Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
        }
        CommandGroup(replacing: .textEditing) {
            Button("Find in Log…") {
                if let window {
                    window.perform(.findInLog)
                } else {
                    logSearch?()
                }
            }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(window == nil && logSearch == nil)
        }
        // HIG, the menu bar › iPadOS: each tab as an item of the View menu,
        // with a key binding.
        CommandGroup(before: .toolbar) {
            Button("Home") {
                window?.perform(.page(.dashboard))
            }
            .keyboardShortcut("1", modifiers: .command)
            .disabled(window == nil)
            Button("Logs") {
                window?.perform(.page(.logs))
            }
            .keyboardShortcut("2", modifiers: .command)
            .disabled(window == nil)
            Button("Settings") {
                window?.perform(.page(.settings))
            }
            .keyboardShortcut("3", modifiers: .command)
            .disabled(window == nil)
        }
        CommandMenu("Connection") {
            // The words of Home's button: Disconnect while it reads so.
            Button {
                guard let window else { return }
                window.perform(window.isConnected ? .disconnect : .connect)
            } label: {
                Text(window?.isConnected == true ? LocalizedStringKey("Disconnect") : LocalizedStringKey("Connect"))
            }
            .keyboardShortcut("k", modifiers: .command)
            .disabled(!(window?.canToggle ?? false))
            Button("Update Key") {
                window?.perform(.updateKey)
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(!(window?.home.canUpdateKey ?? false))
            Divider()
            Button("Servers…") {
                window?.perform(.servers)
            }
            .disabled(!(window?.isConnected ?? false) || (window?.home.serversBeside ?? false))
            Button("Keys…") {
                window?.perform(.keys)
            }
            .disabled(window == nil)
            Button("Test Latency") {
                window?.perform(.testLatency)
            }
            .disabled(!(window?.isConnected ?? false))
        }
    }
}

/// VPN4TV: a command of the menu bar for a window with Home (MainView).
enum VPN4TVWindowCommand {
    case connect
    case disconnect
    case updateKey
    case servers
    case keys
    case testLatency
    case page(NavigationPage)
    case findInLog
}

/// VPN4TV: what a window with Home offers the menu bar now, and how it does
/// it (MainView publishes it for its scene).
struct VPN4TVWindowCommands {
    /// The tunnel's status as Home's button reads it.
    let status: NEVPNStatus
    /// A start from the app prepares its options (ExtensionProfile).
    let isPreparing: Bool
    /// Home's own state (VPN4TVHomeRouter.state).
    let home: VPN4TVHomeState
    let perform: (VPN4TVWindowCommand) -> Void

    /// Home's button reads Disconnect.
    var isConnected: Bool {
        !isPreparing && status.isConnectedStrict
    }

    /// Home's button can be pressed: Connect while off, Disconnect while on,
    /// neither on the way up or down (VPN4TVHomeView.connectEnabled).
    var canToggle: Bool {
        guard !isPreparing else { return false }
        switch status {
        case .disconnected, .connected, .reasserting:
            return true
        default:
            return false
        }
    }
}

struct VPN4TVWindowCommandsKey: FocusedValueKey {
    typealias Value = VPN4TVWindowCommands
}

extension FocusedValues {
    var vpn4tvWindowCommands: VPN4TVWindowCommands? {
        get { self[VPN4TVWindowCommandsKey.self] }
        set { self[VPN4TVWindowCommandsKey.self] = newValue }
    }
}
