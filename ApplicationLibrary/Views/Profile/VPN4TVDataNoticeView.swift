import Library
import SwiftUI

// VPN4TV: what the app sends and to whom, on a screen before first use (App
// Review 5.4 for VPN apps) and in Settings > About with the privacy policy
// (5.1.1). The same facts as vpn4tv.com/privacy.html.
public struct VPN4TVDataNoticeView: View {
    public static let privacyPolicy = URL(string: "https://vpn4tv.com/privacy.html")!

    /// Once per install: in the app's own defaults, which a reinstall clears and
    /// the system never purges (settings.db sits in Library/Caches on tvOS).
    private static let shownKey = "vpn4tv.data_notice_shown"

    public static var shown: Bool {
        get { UserDefaults.standard.bool(forKey: shownKey) }
        set { UserDefaults.standard.set(newValue, forKey: shownKey) }
    }

    /// Set on the first-use screen: its Continue button. Nil in Settings.
    private let onContinue: (() -> Void)?

    public init(onContinue: (() -> Void)? = nil) {
        self.onContinue = onContinue
    }

    public var body: some View {
        #if os(tvOS)
            GeometryReader { proxy in
                ScrollView {
                    content.frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
            }
        #else
            ScrollView { content }
        #endif
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Data VPN4TV uses")
                .font(.title2).fontWeight(.bold)
            item("arrow.triangle.2.circlepath", "Subscription updates",
                 "To update a subscription the app sends its address a random number made when the app was installed, the system name (iOS, tvOS or macOS) and the app version. The number says nothing about the device. The VPN4TV subscription server does not keep them; another provider's subscription gets the same, and that provider answers for it.")
            item("exclamationmark.triangle", "Crash reports",
                 "After a crash the app may send us the device model, the system and app versions and the error text, without account data or anything about your traffic. They are used only to fix bugs and deleted within 90 days.")
            item("doc.text", "The log",
                 "The log stays on this device. It reaches support only when you press Send to support.")
            item("hand.raised", "What we do not do",
                 "No ads, no analytics, no trackers. We do not record your traffic, DNS queries or the sites you visit, and we do not sell or pass your data to anyone.")
            policy
            if let onContinue {
                Button("Continue", action: onContinue)
                    .buttonStyle(.borderedProminent)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("vpn4tv.dataNotice.continue")
            }
        }
        .frame(maxWidth: 900, alignment: .leading)
        .padding()
        .frame(maxWidth: .infinity)
    }

    private func item(_ symbol: String, _ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // tvOS has no browser: the address and a QR for a phone's camera.
    @ViewBuilder private var policy: some View {
        #if os(tvOS)
            HStack(spacing: 24) {
                ExternalQRCodeView(
                    content: Self.privacyPolicy.absoluteString,
                    foregroundColor: CGColor(gray: 0, alpha: 1),
                    backgroundColor: CGColor(gray: 1, alpha: 1)
                )
                .frame(width: 160, height: 160)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Privacy policy").font(.headline)
                    Text(verbatim: "vpn4tv.com/privacy.html").font(.callout).foregroundStyle(.secondary)
                }
            }
        #else
            Link(destination: Self.privacyPolicy) {
                Label("Privacy policy", systemImage: "lock.doc")
            }
        #endif
    }
}
