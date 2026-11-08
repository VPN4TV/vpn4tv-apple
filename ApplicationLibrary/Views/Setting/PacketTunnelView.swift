import Library
import SwiftUI

struct PacketTunnelView: View {
    @EnvironmentObject private var environments: ExtensionEnvironments
    @State private var isLoading = true
    @State private var alert: AlertState?

    @State private var includeAllNetworks = false
    @State private var excludeAPNs = false
    @State private var excludeCellularServices = false
    @State private var excludeLocalNetworks = false
    @State private var enforceRoutes = false
    @State private var excludeDeviceCommunication = false

    init() {}
    var body: some View {
        Group {
            if isLoading {
                ProgressView().onAppear {
                    Task {
                        await loadSettings()
                    }
                }
            } else {
                FormView {
                    // VPN4TV: each switch named by what it does for the person,
                    // with a short hint, not by its NEVPNProtocol property, and no
                    // links to Apple's developer documentation (HIG, writing: no
                    // technical terms without a definition; App Review 2.1: no
                    // placeholder text). The hints follow the SDK's own notes
                    // (NetworkExtension, NEVPNProtocol.h). The first one is
                    // not «Всё через VPN» of the main Settings (Russia direct),
                    // which it leaves as it is: named apart, and its hint says
                    // so; the local network one points to «Обход локальной
                    // сети» there in the same way.
                    #if !os(tvOS)
                        FormToggle("System Traffic Through VPN Too", "All of the device's traffic goes through the VPN, apart from the little the network itself needs: getting an address, Wi-Fi sign-in pages, a paired Apple Watch. The “… Bypass the VPN” switches below make exceptions to it. Which sites bypass the VPN is still decided by “Everything Through VPN” in Settings.", $includeAllNetworks) { newValue in
                            await SharedPreferences.includeAllNetworks.set(newValue)
                            await restartService()
                        }

                        if #available(iOS 16.4, macOS 13.3, *) {
                            FormToggle("Notifications Bypass the VPN", "Notifications from apps come directly, not through the VPN. Only while “System Traffic Through VPN Too” is on.", $excludeAPNs) { newValue in
                                await SharedPreferences.excludeAPNs.set(newValue)
                                await restartService()
                            }

                            FormToggle("Carrier Services Bypass the VPN", "Wi-Fi Calling, MMS and visual voicemail go directly, not through the VPN. Only while “System Traffic Through VPN Too” is on.", $excludeCellularServices) { newValue in
                                await SharedPreferences.excludeCellularServices.set(newValue)
                                await restartService()
                            }
                        }

                        FormToggle("Local Network Bypasses the VPN", "AirPlay, AirDrop, CarPlay, printers and other devices on your network work directly, not through the VPN. Only while “System Traffic Through VPN Too” or “VPN Routes Take Priority” is on. This is the system's exception for the modes above; the usual local network bypass is “Bypass LAN” in Settings.", $excludeLocalNetworks) { newValue in
                            await SharedPreferences.excludeLocalNetworks.set(newValue)
                            await restartService()
                        }

                        FormToggle("VPN Routes Take Priority", "Traffic the VPN's routes cover goes through the VPN even when an app picks Wi-Fi or cellular itself; the rest uses the main network. Takes effect while “System Traffic Through VPN Too” is off.", $enforceRoutes) { newValue in
                            await SharedPreferences.enforceRoutes.set(newValue)
                            await restartService()
                        }

                        if #available(iOS 17.4, macOS 14.4, *) {
                            FormToggle("Connected Devices Bypass the VPN", "Communication with devices connected by cable or Wi-Fi, such as Xcode with an iPhone or Apple TV, goes directly, not through the VPN. Only while “System Traffic Through VPN Too” is on.", $excludeDeviceCommunication) { newValue in
                                await SharedPreferences.excludeDeviceCommunication.set(newValue)
                                await restartService()
                            }
                        }

                    #endif

                    // VPN4TV: red by its role, not painted. No question: what
                    // it resets is on this page and can be switched back.
                    FormButton(role: .destructive) {
                        Task {
                            await SharedPreferences.resetPacketTunnel()
                            await restartService()
                            isLoading = true
                        }
                    } label: {
                        Label("Reset Settings", systemImage: "arrow.counterclockwise")
                    }
                }
            }
        }
        .navigationTitle("Packet Tunnel")
        .alert($alert)
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    /// A running tunnel restarts with the switches (start writes them into the
    /// configuration). VPN4TV: a stopped one gets them in its saved
    /// configuration and start options now, for a start by the system
    /// (Control Center, on-demand, Shortcuts), which replays both.
    private func restartService() async {
        guard let profile = environments.extensionProfile else {
            return
        }
        if profile.status.isConnected {
            do {
                try await profile.restart()
            } catch {
                alert = AlertState(action: "restart service", error: error)
            }
            return
        }
        #if !os(tvOS)
            do {
                try await profile.saveTunnelSettings()
            } catch {
                alert = AlertState(action: "save tunnel settings", error: error)
            }
        #endif
    }

    @MainActor
    private func loadSettings() async {
        #if !os(tvOS)
            includeAllNetworks = await SharedPreferences.includeAllNetworks.get()
            excludeLocalNetworks = await SharedPreferences.excludeLocalNetworks.get()
            enforceRoutes = await SharedPreferences.enforceRoutes.get()
            if #available(iOS 16.4, macOS 13.3, *) {
                excludeAPNs = await SharedPreferences.excludeAPNs.get()
                excludeCellularServices = await SharedPreferences.excludeCellularServices.get()
            }
            if #available(iOS 17.4, macOS 14.4, *) {
                excludeDeviceCommunication = await SharedPreferences.excludeDeviceCommunication.get()
            }
        #endif
        isLoading = false
    }
}
