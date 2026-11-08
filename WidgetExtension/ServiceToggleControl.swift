import AppIntents
import SwiftUI
import WidgetKit

struct ServiceToggleControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(
            kind: WidgetAppConfiguration.widgetControlKind,
            provider: Provider()
        ) { value in
            // VPN4TV: VPN4TV in Control Center in place of sing-box, translated
            // in this extension's Localizable.xcstrings; its symbol the VPN4TV
            // logo, a custom symbol in this extension's asset catalog
            // (tools/icon/control_symbol.py), not sing-box's box. On and off as
            // the control itself shows them, in the system's tint, not
            // sing-box's grey blue.
            ControlWidgetToggle(
                "VPN4TV",
                isOn: value.isOn,
                action: ToggleServiceControlIntent()
            ) { isOn in
                Label(isOn ? "Running" : "Stopped", image: "vpn4tv.logo")
                    .controlWidgetActionHint(isOn ? "Stop" : "Start")
            }
            // VPN4TV: with Settings › App › «Скрывать VPN на заблокированном
            // экране» on, a locked device shows the control in its off state
            // and without its value (HIG, controls: hide sensitive information
            // when the device is locked). Switching from the Lock Screen needs
            // no unlock either way: an intent's authentication policy is
            // fixed when the extension is built (its App Intents metadata),
            // and a control's template cannot pick between two intents.
            .privacySensitive(value.hidesState)
        }
        .displayName("VPN4TV")
        .description("Start or stop VPN4TV.")
    }
}

extension ServiceToggleControl {
    /// VPN4TV: the tunnel's state and whether to hide it on a locked device.
    struct Value: Sendable {
        let isOn: Bool
        let hidesState: Bool
    }

    struct Provider: ControlValueProvider {
        var previewValue: Value {
            Value(isOn: false, hidesState: false)
        }

        func currentValue() async throws -> Value {
            try await Value(
                isOn: WidgetTunnelControl.currentIsStarted(),
                hidesState: VPN4TVWidgetState.hidesStateWhenLocked
            )
        }
    }
}

struct ToggleServiceControlIntent: SetValueIntent {
    static var title: LocalizedStringResource = "Toggle VPN4TV"

    @Parameter(title: "Running")
    var value: Bool

    init() {}

    /// VPN4TV: the widgets' Connect and Disconnect run this intent too, with
    /// the state to switch to.
    init(value: Bool) {
        self.value = value
    }

    func perform() async throws -> some IntentResult {
        try await WidgetTunnelControl.setStarted(value)
        return .result()
    }
}
