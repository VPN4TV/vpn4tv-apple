import Foundation
import Library
import SwiftUI

public enum NavigationPage: Int, CaseIterable, Identifiable {
    public var id: Self {
        self
    }

    case dashboard
    #if os(macOS)
        case groups
        case connections
    #endif
    case logs
    // VPN4TV: no Tools tab: its reports and tests are under Settings >
    // Diagnostics (DiagnosticsView).
    case settings
}

public extension NavigationPage {
    init?(snapshotValue: String) {
        switch snapshotValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "dashboard":
            self = .dashboard
        case "logs":
            self = .logs
        case "settings":
            self = .settings
        #if os(macOS)
            case "groups":
                self = .groups
            case "connections":
                self = .connections
        #endif
        default:
            return nil
        }
    }

    #if os(macOS)
        static var macosDefaultPages: [NavigationPage] {
            [.logs, .settings]
        }
    #endif

    var label: some View {
        Label(title, systemImage: iconImage)
            .tint(.textColor)
    }

    var title: String {
        switch self {
        case .dashboard:
            // VPN4TV: «Главная», as on Android: the tab holds the connection,
            // the key and the server (HIG, tab bars: a label that says what
            // the tab contains); «Панель» was upstream's dashboard.
            return String(localized: "Home")
        #if os(macOS)
            case .groups:
                // VPN4TV: what one chooses there (VPN4TVServersPage).
                return String(localized: "Servers")
            case .connections:
                return String(localized: "Connections")
        #endif
        case .logs:
            return String(localized: "Logs")
        case .settings:
            return String(localized: "Settings")
        }
    }

    // VPN4TV: one kind of symbol, filled by the iPhone's tab bar itself (HIG,
    // tab bars: filled symbols): a house for Home in place of the Mac's
    // command-key window, a plain gear for Settings in place of the circled one.
    private var iconImage: String {
        switch self {
        case .dashboard:
            return "house"
        #if os(macOS)
            case .groups:
                return "server.rack"
            case .connections:
                return "arrow.left.arrow.right"
        #endif
        case .logs:
            return "list.bullet.rectangle"
        case .settings:
            return "gearshape"
        }
    }

    @MainActor
    var contentView: some View {
        Group {
            switch self {
            case .dashboard:
                DashboardView()
            #if os(macOS)
                case .groups:
                    VPN4TVServersPage()
                case .connections:
                    ConnectionListView()
            #endif
            case .logs:
                LogView()
            case .settings:
                #if DEBUG && os(macOS)
                    if Variant.screenshotMode, UserDefaults.standard.string(forKey: "vpn4tv.shot") == "programs" {
                        PerAppView()
                    } else {
                        SettingView()
                    }
                #else
                    SettingView()
                #endif
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        #if os(iOS)
            .background(Color(uiColor: .systemGroupedBackground))
        #endif
    }

    #if os(macOS)
        @MainActor
        func visible(_ profile: ExtensionProfile?) -> Bool {
            switch self {
            case .groups, .connections:
                return profile?.status.isConnectedStrict == true
            default:
                return true
            }
        }
    #endif
}
