import Libbox
import Library
import SwiftUI

@MainActor
public struct DashboardView: View {
    @EnvironmentObject private var environments: ExtensionEnvironments
    @StateObject private var coordinator = DashboardViewModel()
    @StateObject private var cardConfiguration = DashboardCardConfiguration()

    #if os(iOS)
        @State private var remoteServers: [RemoteServer] = []
    #endif

    #if os(macOS)
        @Environment(\.controlActiveState) private var controlActiveState
        @Environment(\.cardConfigurationVersion) private var cardConfigurationVersion
    #endif

    public init() {}

    public var body: some View {
        content
            .alert($coordinator.alert)
            .onAppear {
                coordinator.setEnvironments(environments)
                #if os(macOS)
                    Task { await coordinator.reload() }
                #endif
            }
        // VPN4TV: no menu of upstream's dashboard cards: Home replaced them, and
        // in the bar Home now shows it would sit next to Update key.
        #if os(iOS)
            .onAppear {
                Task { await reloadRemoteServers() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .remoteServersUpdated)) { _ in
                Task { await reloadRemoteServers() }
            }
        #endif
        #if os(tvOS)
            .navigationDestination(item: $environments.pendingImportRemoteProfile) { request in
                NewProfileView(.init(name: request.name, url: request.url))
                    .environmentObject(environments)
                    .onDisappear {
                        environments.profileUpdate.send()
                    }
                    .toolbar {
                        ToolbarItemGroup(placement: .topBarLeading) {
                            BackButton()
                        }
                    }
        }
        #else
        .sheet(item: $environments.pendingImportRemoteProfile) { request in
                    importRemoteProfileSheet(for: request)
                }
        #endif
        #if os(macOS)
            .onChangeCompat(of: controlActiveState) { state in
                guard state != .inactive, Variant.useSystemExtension, !coordinator.isLoading else { return }
                Task { await coordinator.reload() }
        }
        .onChangeCompat(of: cardConfigurationVersion) { _ in
            Task { await cardConfiguration.reload() }
        }
        #endif
    }

    #if os(iOS)
        private func reloadRemoteServers() async {
            remoteServers = await (try? RemoteServerManager.list()) ?? []
        }
    #endif

    private func importRemoteProfileSheet(for request: ImportRemoteProfileRequest) -> some View {
        NavigationSheet(title: "Add Key", onDismiss: {
            environments.profileUpdate.send()
        }, content: {
            NewProfileView(.init(name: request.name, url: request.url))
                .environmentObject(environments)
        })
    }

    @ViewBuilder
    private var content: some View {
        #if os(macOS)
            if Variant.useSystemExtension, !coordinator.systemExtensionInstalled {
                FormView {
                    InstallSystemExtensionButton {
                        await coordinator.reload()
                    }
                }
            } else {
                mainContent
            }
        #else
            mainContent
        #endif
    }

    @ViewBuilder
    private var mainContent: some View {
        if environments.remoteServer != nil {
            RemoteDashboardView(commandClient: environments.commandClient, cardConfiguration: cardConfiguration)
        } else if environments.extensionProfileLoading {
            ProgressView()
        } else {
            localContent
        }
    }

    /// VPN4TV: Android-style single-screen Home in place of the upstream
    /// multi-card dashboard. Other tabs (Groups/Connections/Settings/Logs)
    /// stay reachable via the tab bar / sidebar.
    @ViewBuilder
    private var localContent: some View {
        #if os(iOS)
            // VPN4TV: on the iPhone and the iPad Home comes straight after the
            // data notice, with or without the VPN configuration: a key can be
            // added first, and the first Connect asks for the VPN permission
            // (VPN4TVAllowVPNView from Home, then the system's question; HIG,
            // privacy: ask when people first use what needs it). One Home for
            // both, so it stays as it is when the configuration arrives.
            VPN4TVHomeView()
                .environmentObject(environments.extensionProfile ?? ExtensionProfile.unconfigured)
        #else
            if let profile = environments.extensionProfile {
                VPN4TVHomeView()
                    .environmentObject(profile)
                    .onChangeCompat(of: profile.status) { status in
                        #if os(macOS)
                            if Variant.useSystemExtension, status == .connected {
                                UserServiceEndpointPublisher.shared.refreshEndpointRegistration()
                                UserServiceEndpointPublisher.shared.checkExtensionRequirements()
                            }
                        #endif
                    }
            } else {
                // VPN4TV: an explanation and "Allow VPN" instead of the bare
                // "Install Network Extension" button; Apple TV and the Mac ask
                // for it before Home, as before.
                VPN4TVAllowVPNView {
                    await environments.reload()
                }
            }
        #endif
    }

    private var activeDashboardView: some View {
        ActiveDashboardView(coordinator: coordinator, cardConfiguration: cardConfiguration)
    }
}
