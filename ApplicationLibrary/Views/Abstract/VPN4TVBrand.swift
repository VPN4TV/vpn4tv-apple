import SwiftUI
#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

// VPN4TV: the app's own colours, each with a light and a dark variant and a
// stronger one of each for Increase Contrast (HIG, color: custom colours with
// light, dark and increased-contrast variants; dark mode: 4.5:1 at least in
// every appearance). The system's green, yellow and orange read 1.4–2.3:1 as
// text on the light backgrounds, its red 3.2:1. This file is compiled into the
// widget extension, the intents extension and the share extension too
// (project.pbxproj, the ApplicationLibrary folder's exceptions for
// WidgetExtension, IntentsExtension and ShareExtension), for the widgets'
// state colours and Connect, for the state on the status card of Siri and for
// what a shared key holds: it must keep needing nothing but SwiftUI and UIKit
// or AppKit.
public extension Color {
    /// The purple of the app icon (#6F44E9), for the one main action of a
    /// screen (HIG, branding: brand colour on controls sparingly). White on it:
    /// 5.7:1 light, 5.0:1 dark (a lighter purple, to stand out on black);
    /// Increase Contrast darker: 7.8:1 and 6.8:1.
    static let vpn4tvBrand = adaptiveColor(light: 0x6F44E9, dark: 0x7650EF, lightHighContrast: 0x5530CC, darkHighContrast: 0x5E38DC)

    // Text colours of states, as text on the app's backgrounds: light on white,
    // the grouped background (242, 242, 247) and the bordered buttons' fill
    // (about 227, 227, 233); dark on black and the rows of a sheet (44, 44, 46).
    // Default ≥ 4.5:1 on all of them, Increase Contrast ≥ 5:1 (light ≥ 7:1 on
    // white, dark ≥ 6:1 on 54, 54, 56).

    /// Connected; a fast server (under 800 ms); a key added.
    static let vpn4tvSuccess = adaptiveColor(light: 0x1E7334, dark: 0x30D158, lightHighContrast: 0x006428, darkHighContrast: 0x64E17D)

    /// Connecting or disconnecting; a server of 800 to 1500 ms.
    static let vpn4tvCaution = adaptiveColor(light: 0x825A00, dark: 0xFFD600, lightHighContrast: 0x694800, darkHighContrast: 0xFEDF43)

    /// A slow server (1500 ms and more).
    static let vpn4tvSlow = adaptiveColor(light: 0xAA4400, dark: 0xFF9230, lightHighContrast: 0x913400, darkHighContrast: 0xFFAF6E)

    /// A failure said in text (a refused permission, a key that could not be
    /// added, an expired key).
    static let vpn4tvFailure = adaptiveColor(light: 0xC40018, dark: 0xFF7873, lightHighContrast: 0xA00019, darkHighContrast: 0xFFA09B)

    #if os(iOS)
        /// Disconnect's fill on the iPhone and the iPad: the system's fifth gray
        /// (229 light, 44 dark) under a label in the text colour, 16.7:1 and
        /// 13.9:1; white on the system gray it had read 3.3:1.
        static let vpn4tvDisconnectFill = Color(uiColor: .systemGray5)
    #elseif os(macOS)
        /// Disconnect's fill on the Mac, where the prominent style draws its
        /// label white whatever the label asks: a gray dark enough for white,
        /// 5.1:1 in both appearances (on a rendering on macOS 26 the style
        /// fills with the tint as it is); Increase Contrast darker, 7.5:1.
        static let vpn4tvDisconnectFill = adaptiveColor(light: 0x6E6E73, dark: 0x6E6E73, lightHighContrast: 0x545458, darkHighContrast: 0x545458)
    #endif
}

/// One colour per appearance, chosen by the system as the view's appearance
/// and contrast change: 0xRRGGBB, sRGB.
private func adaptiveColor(light: UInt32, dark: UInt32, lightHighContrast: UInt32, darkHighContrast: UInt32) -> Color {
    #if canImport(UIKit)
        Color(uiColor: UIColor { traits in
            let highContrast = traits.accessibilityContrast == .high
            let value: UInt32 = traits.userInterfaceStyle == .dark
                ? (highContrast ? darkHighContrast : dark)
                : (highContrast ? lightHighContrast : light)
            return UIColor(red: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: 1)
        })
    #elseif canImport(AppKit)
        Color(nsColor: NSColor(name: nil) { appearance in
            let value: UInt32 = switch appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) {
            case .darkAqua?: dark
            case .accessibilityHighContrastAqua?: lightHighContrast
            case .accessibilityHighContrastDarkAqua?: darkHighContrast
            default: light
            }
            return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: 1)
        })
    #endif
}
