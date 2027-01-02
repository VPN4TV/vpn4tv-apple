import Library
import NetworkExtension
import SwiftUI
#if os(iOS)
    import UIKit
#elseif os(macOS)
    import AppKit
#endif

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
                reportsFooter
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

    /// VPN4TV: whether the reports go by themselves: that is the person's
    /// choice (Settings › Data and privacy, ReportUploader.automaticUploadsEnabled).
    private var reportsFooter: Text {
        if !ReportUploader.automaticUploadsEnabled {
            return Text("Sending crash and memory reports is off in Data & Privacy: they stay on this device.")
        }
        return Text("Crash and memory reports go to VPN4TV support by themselves, without keys or settings.")
    }
}

/// VPN4TV: Send to support (ReportUploader.sendUserReport). The log lines are
/// the command client's: it is connected for them while the tunnel runs, and
/// the core sends its saved log first. On the iPhone and the iPad the code
/// stays under the button, selectable, with Copy code and Open support (the
/// same @vpn4tv_support as Settings › About), so it need not be remembered
/// or photographed (HIG, text views: let people copy noneditable text such
/// as a serial number); Apple TV and the Mac show it in an alert.
@MainActor
public struct SendToSupportButton: View {
    @EnvironmentObject private var environments: ExtensionEnvironments
    @State private var sending = false
    @State private var alert: AlertState?
    #if os(iOS)
        @Environment(\.openURL) private var openURL
        /// The last code support got from this screen.
        @State private var sent: ReportUploader.UserReport?
        @State private var codeCopied = false
        @State private var copiedReset: Task<Void, Never>?
    #endif

    /// VPN4TV: in the Logs toolbar: a symbol with its title for VoiceOver and
    /// the pointer, the code in an alert.
    private let inToolbar: Bool

    public init(inToolbar: Bool = false) {
        self.inToolbar = inToolbar
    }

    public var body: some View {
        if inToolbar {
            toolbarButton
        } else {
            sendButton
            #if os(iOS)
                if let sent, let code = sent.code {
                    sentRows(sent, code)
                }
            #endif
        }
    }

    private var toolbarButton: some View {
        Button {
            Task { await send() }
        } label: {
            if sending {
                ProgressView().controlSize(.small)
            } else {
                Label("Send to Support", systemImage: "paperplane")
            }
        }
        #if os(macOS)
        .help("Send to Support")
        #endif
        .disabled(sending)
        .alert($alert)
    }

    private var sendButton: some View {
        FormButton {
            Task { await send() }
        } label: {
            HStack {
                Label("Send to Support", systemImage: "paperplane")
                if sending {
                    Spacer()
                    ProgressView()
                }
            }
        }
        .disabled(sending)
        .alert($alert)
    }

    #if os(iOS)
        /// What was sent and its code, then what to do with the code: rows of
        /// the section under Send to support.
        @ViewBuilder
        private func sentRows(_ report: ReportUploader.UserReport, _ code: String) -> some View {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: Self.title(report))
                    .font(.headline)
                Text(verbatim: Self.told(report))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .padding(.vertical, 2)
            Button {
                copy(code)
            } label: {
                // «Скопировано» for a moment, as the installation ID in Settings.
                if codeCopied {
                    Label("Copied", systemImage: "checkmark")
                } else {
                    Label("Copy Code", systemImage: "doc.on.doc")
                }
            }
            Button {
                openURL.telegram("vpn4tv_support")
            } label: {
                Label("Open Support", systemImage: "questionmark.circle")
            }
        }

        private func copy(_ code: String) {
            UIPasteboard.general.string = code
            withAnimation { codeCopied = true }
            VPN4TVAccessibility.announce(String(localized: "Copied"))
            copiedReset?.cancel()
            copiedReset = Task {
                try? await Task.sleep(nanoseconds: 2 * NSEC_PER_SEC)
                guard !Task.isCancelled else { return }
                withAnimation { codeCopied = false }
            }
        }
    #endif

    private func send() async {
        guard !sending else { return }
        sending = true
        defer { sending = false }
        let report = await Self.report(environments)
        #if os(iOS)
            if report != .failed, !inToolbar {
                // VPN4TV: under the button, with what to do with it; VoiceOver
                // hears it as the alert said it.
                copiedReset?.cancel()
                codeCopied = false
                sent = report
                VPN4TVAccessibility.announce(Self.title(report) + ". " + Self.told(report))
                return
            }
        #endif
        alert = Self.outcome(report)
    }

    private static func title(_ report: ReportUploader.UserReport) -> String {
        if case .kept = report { return String(localized: "Saved, Not Sent Yet") }
        return String(localized: "Sent to Support")
    }

    private static func told(_ report: ReportUploader.UserReport) -> String {
        if case let .kept(code) = report {
            return String(format: String(localized: "There is no connection to support right now. The report will go by itself once there is one: turn the VPN off or wait. Your code: %@. Give it to @vpn4tv_support in Telegram."), code)
        }
        return String(format: String(localized: "Your code: %@. Give it to @vpn4tv_support in Telegram."), report.code ?? "")
    }

    /// What came of it, for an alert: the code, which the text of an alert does
    /// not let copy, or what to do.
    static func outcome(_ report: ReportUploader.UserReport) -> AlertState {
        guard let code = report.code else {
            // VPN4TV: what happened as the title, what to do as the message.
            return AlertState(errorTitle: String(localized: "Couldn't Send"), message: String(localized: "Check the internet connection and try again."))
        }
        #if os(tvOS)
            return AlertState(title: title(report), message: told(report))
        #else
            return AlertState(
                title: title(report),
                message: told(report),
                primaryButton: .default(String(localized: "Copy Code")) {
                    #if os(macOS)
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(code, forType: .string)
                    #else
                        UIPasteboard.general.string = code
                    #endif
                },
                secondaryButton: .cancel(String(localized: "OK"))
            )
        #endif
    }

    /// Gathers the report and sends it, or keeps it when support cannot be reached.
    /// `error`: what the screen says at this moment, when it is sent from there.
    static func report(_ environments: ExtensionEnvironments, error: String? = nil) async -> ReportUploader.UserReport {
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
        let tunnel = describe(status)
        // VPN4TV: xray's lines and the bridges' check come from the running
        // extension; the previous session from the storage (RunJournal).
        let tunnelUp = status?.isConnected == true
        // The device's clock, settings and networks first, as Android's.
        var state = (error.map { ["sent from an error on the screen: \(LogPrivacy.redactLinks($0))"] } ?? []) + (await ReportState.lines(tunnel: tunnel))
        if tunnelUp, let profile = environments.extensionProfile {
            state += await profile.supportState()
        }
        // VPN4TV: the App Store country and the purchases' order numbers
        // (StoreKeys), where the key is bought in the app or was.
        let store = await StoreKeys.reportLines()
        if StoreBilling.shared.buysInStore || store.count > 1 {
            state += store
        }
        let report = state
        return await BlockingIO.run {
            ReportUploader.sendUserReport(
                logLines: lines, hwid: hwid, tunnel: tunnel, state: report,
                previousSession: RunJournal.previousSession(in: FilePath.workingDirectory, tunnelUp: tunnelUp)
            )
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

public extension View {
    /// VPN4TV: the errors of every screen under this one can be sent to support from their alert.
    func vpn4tvReportsErrors(_ environments: ExtensionEnvironments) -> some View {
        environment(\.reportError) { error in
            SendToSupportButton.outcome(await SendToSupportButton.report(environments, error: error))
        }
    }
}
