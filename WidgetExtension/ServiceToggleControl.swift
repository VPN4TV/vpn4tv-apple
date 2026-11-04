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
            // in this extension's Localizable.xcstrings.
            ControlWidgetToggle(
                "VPN4TV",
                isOn: value,
                action: ToggleServiceControlIntent()
            ) { isOn in
                Label(isOn ? "Running" : "Stopped", systemImage: "shippingbox.fill")
                    .controlWidgetActionHint(isOn ? "Stop" : "Start")
            }
            .tint(.init(red: CGFloat(Double(69) / 255), green: CGFloat(Double(90) / 255), blue: CGFloat(Double(100) / 255)))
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
