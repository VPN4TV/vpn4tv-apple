import Foundation
#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

// VPN4TV: what the accessibility of the app's own screens shares.
public enum VPN4TVAccessibility {
    /// The app runs under its UI tests (SFIUITests, SFTUITests start it with
    /// the launch argument `-vpn4tv.ui_tests YES`): only then the home screen's
    /// status carries its language-independent key as its accessibility value,
    /// which VoiceOver would read after the status («Подключено, connected»).
    public static let underUITests = UserDefaults.standard.bool(forKey: "vpn4tv.ui_tests")

    /// Says a change that VoiceOver would otherwise miss, such as the VPN
    /// coming up after Connect (HIG, VoiceOver › navigation: inform VoiceOver
    /// when visible content changes), after what it is saying now rather than
    /// over it.
    @MainActor
    public static func announce(_ text: String) {
        guard !text.isEmpty else { return }
        #if canImport(UIKit)
            let attributes: [NSAttributedString.Key: Any]
            if #available(iOS 17.0, tvOS 17.0, *) {
                attributes = [.accessibilitySpeechAnnouncementPriority: UIAccessibilityPriority.low]
            } else {
                attributes = [.accessibilitySpeechQueueAnnouncement: true]
            }
            UIAccessibility.post(notification: .announcement, argument: NSAttributedString(string: text, attributes: attributes))
        #elseif canImport(AppKit)
            NSAccessibility.post(
                element: NSApp.mainWindow ?? NSApp as Any,
                notification: .announcementRequested,
                userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue]
            )
        #endif
    }
}
