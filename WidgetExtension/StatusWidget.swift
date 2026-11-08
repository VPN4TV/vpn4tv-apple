import AppIntents
import NetworkExtension
import SwiftUI
import WidgetKit

// VPN4TV: the VPN's state on the iPhone's and the iPad's Home Screen, Lock
// Screen and in StandBy (HIG, widgets: dynamic information, a deep link to
// the right place, accessory widgets as information rather than another way
// to launch the app). The small size (Home Screen, Today, StandBy, CarPlay,
// the iPad's Lock Screen, Apple HomeView): the state, the server, the time
// connected by the system's own timer, and one Connect or Disconnect button
// on the Control Center control's intent; a tap elsewhere opens Home. The
// Lock Screen's circular (a filled shield when connected, an outline when
// not), rectangular and inline sizes. No key: «Добавьте ключ», a tap opens
// Add Key. The state comes from the system (NETunnelProviderManager, as
// WidgetTunnelControl), the server and the key from what the app keeps in
// the App Group (VPN4TVWidgetState); the app and the tunnel reload the
// timeline when they change. The server's name is hidden on a locked device;
// the state too with Settings › App › «Скрывать VPN на заблокированном
// экране». A redacted text stays a strip of its own length in its own place,
// so with the state hidden every state draws the same lines (no time
// connected, the same second line), and a locked device's version draws one
// look for every state (StatusWidgetView.look). Never the key's name: Apple
// HomeView shows a widget to the whole household.

struct StatusWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetAppConfiguration.widgetStatusKind, provider: StatusProvider()) { entry in
            StatusWidgetView(entry: entry)
        }
        .configurationDisplayName("VPN4TV")
        .description("Keep track of the VPN's status and server, and connect or disconnect with one tap.")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct StatusEntry: TimelineEntry, Sendable {
    enum Tunnel: Sendable, Equatable {
        /// No VPN configuration yet: the VPN has not been allowed in the app.
        case notAllowed
        case disconnected
        case connecting
        case connected
        case disconnecting
    }

    let date: Date
    let tunnel: Tunnel
    /// When it connected, while connected: the timer counts from it.
    let connectedDate: Date?
    let hasKey: Bool
    /// The server, named as the app names it.
    let server: String?
    /// Hide the state on a locked device too, not only the server.
    let hidesState: Bool

    /// As the Control Center control: on while it is up or coming up.
    var isStarted: Bool {
        tunnel == .connecting || tunnel == .connected
    }

    /// What a locked device shows with the state hidden: one look whatever
    /// the state, so neither a line nor the length of a redacted word tells
    /// it. The server is named the same in every state then (entry(settle:)).
    var lockedLook: StatusEntry {
        StatusEntry(date: date, tunnel: .disconnected, connectedDate: nil, hasKey: hasKey, server: server, hidesState: true)
    }

    /// The widget gallery's and the placeholder's: realistic, not the
    /// person's (HIG, widgets › previews).
    static var sample: StatusEntry {
        StatusEntry(
            date: Date(),
            tunnel: .connected,
            connectedDate: Date().addingTimeInterval(-25 * 60),
            hasKey: true,
            server: String(localized: "Auto (Best)"),
            hidesState: false
        )
    }
}

struct StatusProvider: TimelineProvider {
    func placeholder(in _: Context) -> StatusEntry {
        .sample
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (StatusEntry) -> Void) {
        if context.isPreview {
            completion(.sample)
            return
        }
        Task {
            await completion(Self.entry(settle: 0))
        }
    }

    func getTimeline(in _: Context, completion: @escaping @Sendable (Timeline<StatusEntry>) -> Void) {
        Task {
            // A reload asked for while a start or a stop is still under way
            // (the tunnel asks before the system says connected) waits a
            // moment for it to settle.
            let entry = await Self.entry(settle: 2.5)
            completion(Timeline(entries: [entry], policy: Self.policy(for: entry)))
        }
    }

    static func entry(settle: TimeInterval) async -> StatusEntry {
        let snapshot = await WidgetTunnelControl.snapshot(settle: settle)
        let tunnel: StatusEntry.Tunnel
        if !snapshot.configured {
            tunnel = .notAllowed
        } else {
            switch snapshot.status {
            case .connecting:
                tunnel = .connecting
            case .connected, .reasserting:
                // A change of network keeps it «Подключено», as Home.
                tunnel = .connected
            case .disconnecting:
                tunnel = .disconnecting
            default:
                tunnel = .disconnected
            }
        }
        let hidesState = VPN4TVWidgetState.hidesStateWhenLocked
        return StatusEntry(
            date: Date(),
            tunnel: tunnel,
            connectedDate: tunnel == .connected ? snapshot.connectedDate : nil,
            hasKey: VPN4TVWidgetState.hasKey,
            // With the state hidden, «Авто (лучший)» in every state, not
            // «Авто — <server>» while connected: the strip's length would
            // tell it.
            server: VPN4TVWidgetState.serverLabel(connected: tunnel == .connected && !hidesState),
            hidesState: hidesState
        )
    }

    /// The app and the tunnel reload on every change; the timer runs by
    /// itself. A step still under way is looked at again in a minute, and a
    /// connection once an hour, in case the tunnel ended without a word (the
    /// system stopped the extension); the update budget allows that.
    static func policy(for entry: StatusEntry) -> TimelineReloadPolicy {
        switch entry.tunnel {
        case .connecting, .disconnecting:
            return .after(Date().addingTimeInterval(60))
        case .connected:
            return .after(Date().addingTimeInterval(60 * 60))
        case .notAllowed, .disconnected:
            return .never
        }
    }
}

struct StatusWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.redactionReasons) private var redactionReasons
    let entry: StatusEntry

    var body: some View {
        content
            // Removable, so it shows in StandBy and on the iPad's Lock Screen.
            .containerBackground(for: .widget) {
                background
            }
            .widgetURL(entry.hasKey ? WidgetDeepLink.home : WidgetDeepLink.addKey)
    }

    /// What the widget draws. WidgetKit draws a locked device's version with
    /// the privacy redaction reason and lets a widget give it its own look
    /// (WidgetKit › Creating a widget extension › Hide sensitive content:
    /// «read out the privacy property, and provide custom placeholder
    /// views»): with the state hidden, the same look for every state. What a
    /// tap does still follows the real state (ConnectButton).
    private var look: StatusEntry {
        entry.hidesState && redactionReasons.contains(.privacy) ? entry.lockedLook : entry
    }

    @ViewBuilder private var content: some View {
        switch family {
        case .accessoryCircular:
            CircularStatusView(entry: look)
        case .accessoryRectangular:
            RectangularStatusView(entry: look)
        case .accessoryInline:
            InlineStatusView(entry: look)
        default:
            SmallStatusView(entry: look, actual: entry)
        }
    }

    /// The Home Screen's: white in the light appearance, the system's dark
    /// gray in the dark one, as the system's own widgets. None behind the
    /// Lock Screen's.
    @ViewBuilder private var background: some View {
        switch family {
        case .accessoryCircular, .accessoryRectangular, .accessoryInline:
            Color.clear
        default:
            Color(uiColor: UIColor { traits in
                traits.userInterfaceStyle == .dark ? .secondarySystemBackground : .systemBackground
            })
        }
    }
}

// MARK: - The state's words, symbol and colour

private extension StatusEntry {
    var stateTitle: String {
        switch tunnel {
        case .connected:
            return String(localized: "Connected")
        case .connecting:
            return String(localized: "Connecting")
        case .disconnecting:
            return String(localized: "Disconnecting")
        case .notAllowed, .disconnected:
            return String(localized: "Disconnected")
        }
    }

    /// A filled shield when connected, half filled on the way, an outline
    /// when not.
    var stateSymbol: String {
        switch tunnel {
        case .connected:
            return "shield.fill"
        case .connecting, .disconnecting:
            return "shield.lefthalf.filled"
        case .notAllowed, .disconnected:
            return "shield"
        }
    }

    /// The app's state colours (VPN4TVBrand). None that tells the state when
    /// it is to be hidden: a redacted text keeps its colour.
    var stateColor: Color {
        if hidesState {
            return .primary
        }
        switch tunnel {
        case .connected:
            return .vpn4tvSuccess
        case .connecting, .disconnecting:
            return .vpn4tvCaution
        case .notAllowed, .disconnected:
            return .secondary
        }
    }
}

/// The state with its symbol, in the accent group for the tinted and clear
/// Home Screen; dimmed by the system while a tap of the button is under way.
private struct StateLabel: View {
    let entry: StatusEntry

    var body: some View {
        Label {
            Text(verbatim: entry.stateTitle)
        } icon: {
            Image(systemName: entry.stateSymbol)
        }
        .foregroundStyle(entry.stateColor)
        .widgetAccentable()
        .privacySensitive(entry.hidesState)
        .invalidatableContent()
    }
}

/// «Добавьте ключ»: a tap anywhere opens Add Key (the widget's URL).
private struct AddKeyLabel: View {
    var body: some View {
        Label {
            Text("Add a key")
        } icon: {
            Image(systemName: "key")
        }
        .widgetAccentable()
    }
}

// MARK: - Small (Home Screen, Today, StandBy, the iPad's Lock Screen, HomeView)

private struct SmallStatusView: View {
    /// What it shows.
    let entry: StatusEntry
    /// The real state, for what the button does.
    let actual: StatusEntry

    /// The state, the time connected and the server (two lines at most),
    /// then the button: within the 116 pt that the smallest iPhone leaves
    /// inside the margins at the default text size. With the state hidden,
    /// the same lines in every state: no time connected, whose line alone
    /// would say connected, and the server also before the VPN is allowed.
    var body: some View {
        if entry.hasKey {
            VStack(alignment: .leading, spacing: 2) {
                StateLabel(entry: entry)
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if !entry.hidesState, let since = entry.connectedDate {
                    Text(since, style: .timer)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(1)
                }
                if let server = entry.server, entry.tunnel != .notAllowed || entry.hidesState {
                    Text(verbatim: server)
                        .font(.footnote)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                        .privacySensitive()
                }
                Spacer(minLength: 4)
                ConnectButton(entry: entry, actual: actual)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                AddKeyLabel()
                    .font(.headline)
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 4)
                Text(verbatim: "VPN4TV")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

/// Connect or Disconnect, as Home's button: Connect in the brand purple (the
/// one place the owner allows it), Disconnect the system's fifth gray under
/// the text colour. With the state hidden, both in the gray: the colour
/// would tell it on a locked device. Before the VPN is allowed, Connect opens
/// Home with the VPN permission (vpn4tv://connect: VPN4TVAllowVPNView, as
/// Home's own Connect), and the app connects once it is given.
private struct ConnectButton: View {
    /// What it shows.
    let entry: StatusEntry
    /// What a tap does: the real state, also when a locked device shows one
    /// look for every state.
    let actual: StatusEntry

    var body: some View {
        if actual.tunnel == .notAllowed {
            Link(destination: WidgetDeepLink.connect) {
                label
            }
            .buttonStyle(.borderedProminent)
            .tint(tint)
        } else {
            Button(intent: ToggleServiceControlIntent(value: !actual.isStarted)) {
                label
            }
            .buttonStyle(.borderedProminent)
            .tint(tint)
        }
    }

    private var plain: Bool {
        entry.isStarted || entry.hidesState
    }

    private var tint: Color {
        plain ? .vpn4tvDisconnectFill : .vpn4tvBrand
    }

    private var label: some View {
        Text(verbatim: entry.isStarted ? String(localized: "Disconnect") : String(localized: "Connect"))
            .font(.footnote.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity)
            .foregroundStyle(plain ? AnyShapeStyle(Color.primary) : AnyShapeStyle(Color.white))
            .privacySensitive(entry.hidesState)
    }
}

// MARK: - Lock Screen

private struct CircularStatusView: View {
    let entry: StatusEntry

    var body: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 1) {
                // VoiceOver hears the state, or «Добавьте ключ», then «VPN»;
                // the state hidden with the symbol on a locked device.
                Group {
                    if entry.hasKey {
                        Image(systemName: entry.stateSymbol)
                            .accessibilityLabel(Text(verbatim: entry.stateTitle))
                            .privacySensitive(entry.hidesState)
                    } else {
                        Image(systemName: "key")
                            .accessibilityLabel(Text("Add a key"))
                    }
                }
                .font(.title3.weight(.semibold))
                .widgetAccentable()
                Text(verbatim: "VPN")
                    .font(.caption2.weight(.semibold))
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// The state, then the server and the time connected while connected, else
/// «VPN4TV»; with the state hidden «VPN4TV» in every state: a hidden server
/// and timer under it would say connected.
private struct RectangularStatusView: View {
    let entry: StatusEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if !entry.hasKey {
                AddKeyLabel()
                    .font(.headline)
                Text(verbatim: "VPN4TV")
                    .foregroundStyle(.secondary)
            } else {
                StateLabel(entry: entry)
                    .font(.headline)
                if entry.tunnel == .connected, !entry.hidesState {
                    if let server = entry.server {
                        Text(verbatim: server)
                            .privacySensitive()
                    }
                    if let since = entry.connectedDate {
                        Text(since, style: .timer)
                            .monospacedDigit()
                            .multilineTextAlignment(.leading)
                    }
                } else {
                    Text(verbatim: "VPN4TV")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// «VPN: <server>» while connected (the server hidden on a locked device),
/// else «VPN: <state>». With the state hidden «VPN: <state>» in every state
/// with the state's symbol, as the circular and the rectangular sizes, the
/// whole line hidden on a locked device. The locked device's version is
/// drawn from lockedLook (StatusWidgetView.look): there the same words and
/// the same outline in every state.
private struct InlineStatusView: View {
    let entry: StatusEntry

    var body: some View {
        if !entry.hasKey {
            Label(String(format: String(localized: "VPN: %@"), String(localized: "Add a key")), systemImage: "key")
        } else if entry.hidesState {
            Label(String(format: String(localized: "VPN: %@"), entry.stateTitle), systemImage: entry.stateSymbol)
                .privacySensitive()
        } else if entry.tunnel == .connected, let server = entry.server {
            Label(String(format: String(localized: "VPN: %@"), server), systemImage: entry.stateSymbol)
                .privacySensitive()
        } else {
            Label(String(format: String(localized: "VPN: %@"), entry.stateTitle), systemImage: entry.stateSymbol)
        }
    }
}
