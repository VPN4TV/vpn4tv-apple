import Library
import NetworkExtension
import SwiftUI

// VPN4TV: Settings > Diagnostics, what was the Tools tab: Send to support, the
// crash and OOM reports (they also go to support by themselves,
// ReportUploader) and the network tests. The upstream tab with its unread
// badge, its jump to the reports when one came from an Apple TV, and the
// Taiwan flag probe (a China censorship check) are gone. The upstream
// Endpoints (Tailscale/OpenConnect/OpenVPN), USB/IP, SSH-terminal and
// remote-control sections went earlier together with their libbox APIs.
@MainActor
public struct DiagnosticsView: View {
    public init() {}

    public var body: some View {
        FormView {
            Section {
                SendToSupportButton()
            } footer: {
                Text("Sends the last lines of the log and the newest crash report to VPN4TV support, without keys or the installation ID, and shows a code to give to @vpn4tv_support.")
            }

            Section {
                FormNavigationLink {
                    CrashReportListView()
                } label: {
                    Label("Crash Report", systemImage: "ladybug")
                }
                FormNavigationLink {
                    OOMReportListView()
                } label: {
                    Label("OOM Report", systemImage: "memorychip")
                }
            } footer: {
                Text("Crash and memory reports go to VPN4TV support by themselves, without keys or settings.")
            }

            Section("Network") {
                FormNavigationLink {
                    NetworkQualityView()
                } label: {
                    Label("Network Quality", systemImage: "network")
                }
                FormNavigationLink {
                    STUNTestView()
                } label: {
                    Label("STUN Test", systemImage: "arrow.triangle.swap")
                }
            }
        }
        .navigationTitle("Diagnostics")
    }
}

/// VPN4TV: Send to support (ReportUploader.sendUserReport). The log lines are
/// the command client's: it is connected for them while the tunnel runs, and
/// the core sends its saved log first.
@MainActor
public struct SendToSupportButton: View {
    @EnvironmentObject private var environments: ExtensionEnvironments
    @State private var sending = false
    @State private var alert: AlertState?

    public init() {}

    public var body: some View {
        FormButton {
            Task { await send() }
        } label: {
            HStack {
                Label("Send to support", systemImage: "paperplane")
                if sending {
                    Spacer()
                    ProgressView()
                }
            }
        }
        .disabled(sending)
        .alert($alert)
    }

    private func send() async {
        guard !sending else { return }
        sending = true
        defer { sending = false }
        let client = environments.commandClient
        let status = environments.extensionProfile?.status
        if status?.isConnected == true {
            environments.connect()
            var waited = 0
            while !(client.isConnected && client.initialLogsReceived), waited < 30 {
                try? await Task.sleep(nanoseconds: 100 * NSEC_PER_MSEC)
                waited += 1
            }
        }
        let lines = client.logBuffer.entries.suffix(1000).map(\.message)
        let hwid = await HwidService.get()
        let tunnel = Self.describe(status)
        let code = await BlockingIO.run {
            ReportUploader.sendUserReport(logLines: lines, hwid: hwid, tunnel: tunnel)
        }
        if let code {
            alert = AlertState(
                title: String(localized: "Sent to support"),
                message: String(format: String(localized: "Your code: %@. Give it to @vpn4tv_support in Telegram."), code)
            )
        } else {
            // VPN4TV: what happened as the title, what to do as the message.
            alert = AlertState(errorTitle: String(localized: "Couldn't send"), message: String(localized: "Check the internet connection and try again."))
        }
    }

    private static func describe(_ status: NEVPNStatus?) -> String {
        guard let status else { return "no VPN configuration" }
        switch status {
        case .connected: return "connected"
        case .connecting: return "connecting"
        case .reasserting: return "reasserting"
        case .disconnecting: return "disconnecting"
        case .disconnected: return "disconnected"
        case .invalid: return "invalid"
        @unknown default: return "unknown"
        }
    }
}
