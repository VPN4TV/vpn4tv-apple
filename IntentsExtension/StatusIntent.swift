import AppIntents
import Foundation
import Libbox
import Library
import NetworkExtension
import SwiftUI

/// VPN4TV: «Работает ли VPN4TV?» with a card: the state, the server and the
/// time connected (HIG, snippets: what the person asked for, without opening
/// the app; under 400 pt). The only command with a card and a reply: the
/// others stay silent for automations (upstream 1d9b4b6: a dialog makes
/// Shortcuts ask for a confirmation), and «Is VPN4TV Running», a plain yes or
/// no, stays for them. The full reply says it all for AirPods and HomePod; next
/// to the card only the state.
struct ShowServiceStatusIntent: AppIntent {
    static var title: LocalizedStringResource = "VPN4TV Status"

    static var description =
        IntentDescription("Shows whether VPN4TV is connected, to which server and for how long.")

    static var parameterSummary: some ParameterSummary {
        Summary("VPN4TV Status")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog & ShowsSnippetView {
        let status = await VPNStatusSnapshot.load()
        return .result(value: status.state == .connected, dialog: status.dialog, view: VPNStatusCard(status: status))
    }
}

/// What the card and the reply tell, read when the command runs.
struct VPNStatusSnapshot: Sendable {
    enum State: Sendable {
        case notAllowed, disconnected, connecting, connected, disconnecting
    }

    let state: State
    /// As Home names it: «Авто — <server>» or the server's whole name.
    let server: String?
    let connectedSince: Date?

    @MainActor
    static func load() async -> VPNStatusSnapshot {
        guard let profile = try? await ExtensionProfile.load() else {
            return VPNStatusSnapshot(state: .notAllowed, server: nil, connectedSince: nil)
        }
        let state: State
        switch profile.liveStatus {
        case .connected, .reasserting:
            state = .connected
        case .connecting:
            state = .connecting
        case .disconnecting:
            state = .disconnecting
        default:
            state = .disconnected
        }
        guard state == .connected else {
            return VPNStatusSnapshot(state: state, server: nil, connectedSince: nil)
        }
        let server = await liveServer() ?? VPN4TVWidgetState.currentServer()?.label(connected: true)
        return VPNStatusSnapshot(state: state, server: server, connectedSince: profile.liveConnectedDate)
    }

    /// The server from the running core's groups, as Home reads them: the
    /// selector it switches with, and for «Авто» the server the urltest group
    /// picked. A second at most; nil when the core does not answer.
    @MainActor
    private static func liveServer() async -> String? {
        let client = CommandClient(.groups)
        client.connect()
        defer { client.disconnect() }
        let deadline = ProcessInfo.processInfo.systemUptime + 1.5
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let groups = client.groups, !groups.isEmpty {
                return label(groups)
            }
            try? await Task.sleep(nanoseconds: 100 * NSEC_PER_MSEC)
        }
        return nil
    }

    private static func label(_ groups: [LibboxOutboundGroup]) -> String? {
        guard let group = groups.first(where: { $0.type == "selector" && $0.selectable }) ?? groups.first(where: { $0.selectable }) else {
            return nil
        }
        guard group.selected == VPN4TVServers.autoTag else {
            return group.selected.isEmpty ? nil : group.selected
        }
        return VPN4TVWidgetState.Server(
            selected: VPN4TVServers.autoTag,
            autoPick: groups.first { $0.tag == VPN4TVServers.autoTag }?.selected
        ).label(connected: true)
    }

    /// The full reply when nothing can be seen (AirPods, HomePod, CarPlay);
    /// next to the card only the state. Without the app's name (HIG, App
    /// Shortcuts: the system says it).
    var dialog: IntentDialog {
        switch state {
        case .notAllowed:
            // VPN4TV: the iPhone and the iPad ask for the VPN at the first
            // Connect on Home; the Mac before Home, as it did.
            #if os(iOS)
                return IntentDialog(full: "VPN is off. Open VPN4TV and press Connect to allow the VPN.", supporting: "VPN is off.")
            #else
                return IntentDialog(full: "VPN is off. Open VPN4TV and allow the VPN first.", supporting: "VPN is off.")
            #endif
        case .disconnected:
            return "VPN is off."
        case .connecting:
            return "VPN is connecting."
        case .disconnecting:
            return "VPN is disconnecting."
        case .connected:
            let time = connectedSince.flatMap(Self.spokenDuration)
            switch (server, time) {
            case let (server?, time?):
                return IntentDialog(full: "VPN is connected. Server: \(Self.spoken(server)). Time connected: \(time).", supporting: "VPN is connected.")
            case let (server?, nil):
                return IntentDialog(full: "VPN is connected. Server: \(Self.spoken(server)).", supporting: "VPN is connected.")
            case let (nil, time?):
                return IntentDialog(full: "VPN is connected. Time connected: \(time).", supporting: "VPN is connected.")
            case (nil, nil):
                return "VPN is connected."
            }
        }
    }

    /// The server's country before its name, when its prefix tells one: a
    /// voice says «Франция» better than «FR10T». The name stays whole.
    private static func spoken(_ server: String) -> String {
        let name = server.components(separatedBy: " — ").last ?? server
        guard let country = VPN4TVServers.countryName(of: name) else { return server }
        return "\(country), \(server)"
    }

    /// «1 час 5 минут» in the language of the reply.
    private static func spokenDuration(since date: Date) -> String? {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = [.day, .hour, .minute]
        formatter.maximumUnitCount = 2
        var calendar = Calendar.current
        calendar.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? Locale.current.identifier)
        formatter.calendar = calendar
        let seconds = max(Date().timeIntervalSince(date), 60)
        return formatter.string(from: seconds)
    }
}

/// The card: the state in its colour (VPN4TVBrand, compiled into this
/// extension) with the shield of the widgets, then the server and the time
/// connected, which keeps counting. About 160 pt high; the text grows up to the
/// third accessibility size, about 320 pt, under the 400 pt a card may take
/// (HIG, snippets).
struct VPNStatusCard: View {
    let status: VPNStatusSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.title2)
                    .accessibilityHidden(true)
                Text(stateText)
                    .font(.title3.bold())
            }
            .foregroundStyle(color)
            if let server = status.server {
                row("Server") {
                    Text(verbatim: server)
                        .lineLimit(2)
                }
            }
            if let since = status.connectedSince {
                row("Time Connected") {
                    Text(since, style: .timer)
                        .monospacedDigit()
                }
            }
            if status.state == .notAllowed {
                notAllowedHint
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
    }

    /// What to do while the VPN is not allowed: on the iPhone and the iPad
    /// the app asks for it at the first Connect on Home.
    private var notAllowedHint: Text {
        #if os(iOS)
            Text("Open VPN4TV and press Connect to allow the VPN.")
        #else
            Text("Open VPN4TV and allow the VPN first.")
        #endif
    }

    private func row(_ title: LocalizedStringKey, @ViewBuilder value: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            value()
                .font(.body)
        }
        .accessibilityElement(children: .combine)
    }

    private var stateText: LocalizedStringKey {
        switch status.state {
        case .connected: "Connected"
        case .connecting: "Connecting"
        case .disconnecting: "Disconnecting"
        case .notAllowed, .disconnected: "Disconnected"
        }
    }

    private var symbol: String {
        switch status.state {
        case .connected: "shield.fill"
        case .connecting, .disconnecting: "shield.lefthalf.filled"
        case .notAllowed, .disconnected: "shield"
        }
    }

    private var color: Color {
        switch status.state {
        case .connected: .vpn4tvSuccess
        case .connecting, .disconnecting: .vpn4tvCaution
        case .notAllowed, .disconnected: .secondary
        }
    }
}
