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
                isOn: value,
                action: ToggleServiceControlIntent()
            ) { isOn in
                Label(isOn ? "Running" : "Stopped", image: "vpn4tv.logo")
                    .controlWidgetActionHint(isOn ? "Stop" : "Start")
            }
        }
        .displayName("VPN4TV")
        .description("Start or stop VPN4TV.")
    }
}

extension ServiceToggleControl {
    struct Provider: ControlValueProvider {
        var previewValue: Bool {
            false
        }

        func currentValue() async throws -> Bool {
            try await WidgetTunnelControl.currentIsStarted()
        }
    }
}

struct ToggleServiceControlIntent: SetValueIntent {
    static var title: LocalizedStringResource = "Toggle VPN4TV"

    @Parameter(title: "Running")
    var value: Bool

    func perform() async throws -> some IntentResult {
        try await WidgetTunnelControl.setStarted(value)
        return .result()
    }
}
