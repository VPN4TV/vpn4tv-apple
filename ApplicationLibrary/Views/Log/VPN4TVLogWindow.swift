#if os(iOS)
    import Library
    import SwiftUI

    /// VPN4TV: the log in a window of its own on the iPad (HIG, windows: offer
    /// to view content in a new window), beside Home while servers are
    /// switched, as when talking to support. «Открыть в новом окне» in the
    /// log's bar opens it where the system allows several windows, from iOS
    /// 16.1, where SFI's Application has its scene (WindowGroup(for:)). The
    /// one value: one log window, brought to the front when it is open
    /// already (OpenWindowAction).
    public enum VPN4TVLogWindow: String, Codable, Hashable {
        case log

        /// The scene's identifier (SFI's Application).
        public static let id = "vpn4tv.log"
    }

    /// VPN4TV: the log window's content: the log with its own bar, its title
    /// and its search (⌘F: VPN4TVLogSearchAction for the menu bar). No place
    /// for links and Home Screen quick actions: they go to a window with
    /// Home (no external events here; MainView takes them all). The command
    /// client is connected as the log tab connects it.
    public struct VPN4TVLogWindowView: View {
        @EnvironmentObject private var environments: ExtensionEnvironments
        @Environment(\.scenePhase) private var scenePhase
        @State private var searchRequested = false

        public init() {}

        public var body: some View {
            NavigationStackCompat {
                LogView()
                    .navigationTitle("Logs")
                    .navigationBarTitleDisplayMode(.inline)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .systemGroupedBackground))
            }
            .environment(\.vpn4tvLogWindow, true)
            .environment(\.vpn4tvLogSearchRequested, $searchRequested)
            .focusedSceneValue(\.vpn4tvLogSearch, VPN4TVLogSearchAction { searchRequested = true })
            .handlesExternalEvents(preferring: [], allowing: [])
            .onAppear {
                environments.connect()
            }
            .onChangeCompat(of: scenePhase) { phase in
                if phase == .active {
                    environments.connect()
                }
            }
        }
    }

    /// VPN4TV: «Открыть в новом окне» in the log's bar.
    @available(iOS 16.1, *)
    struct OpenLogWindowButton: View {
        @Environment(\.openWindow) private var openWindow

        var body: some View {
            Button {
                openWindow(id: VPN4TVLogWindow.id, value: VPN4TVLogWindow.log)
            } label: {
                Label("Open in New Window", systemImage: "macwindow.badge.plus")
            }
        }
    }

    /// VPN4TV: the menu bar's Find in Log… (⌘F) for the focused log window
    /// (VPN4TVCommands); a window with Home has its own way to it.
    public struct VPN4TVLogSearchAction {
        private let run: () -> Void

        public init(_ run: @escaping () -> Void) {
            self.run = run
        }

        public func callAsFunction() {
            run()
        }
    }

    public struct VPN4TVLogSearchKey: FocusedValueKey {
        public typealias Value = VPN4TVLogSearchAction
    }

    public extension FocusedValues {
        var vpn4tvLogSearch: VPN4TVLogSearchAction? {
            get { self[VPN4TVLogSearchKey.self] }
            set { self[VPN4TVLogSearchKey.self] = newValue }
        }
    }

    public extension EnvironmentValues {
        private struct LogWindowKey: EnvironmentKey {
            static let defaultValue = false
        }

        private struct LogSearchRequestedKey: EnvironmentKey {
            static let defaultValue: Binding<Bool> = .constant(false)
        }

        /// VPN4TV: the log stands in a window of its own (VPN4TVLogWindowView).
        var vpn4tvLogWindow: Bool {
            get { self[LogWindowKey.self] }
            set { self[LogWindowKey.self] = newValue }
        }

        /// VPN4TV: the menu bar asked for the log's search (⌘F); the log
        /// opens it and sets this back.
        var vpn4tvLogSearchRequested: Binding<Bool> {
            get { self[LogSearchRequestedKey.self] }
            set { self[LogSearchRequestedKey.self] = newValue }
        }
    }
#endif
