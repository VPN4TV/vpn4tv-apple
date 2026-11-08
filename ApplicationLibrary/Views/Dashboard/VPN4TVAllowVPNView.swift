import Library
import SwiftUI

// VPN4TV: before the VPN configuration exists: what the permission is for and
// one Continue button, in place of upstream's bare "Install Network
// Extension". Continue, not "Allow VPN": the screen before a system alert must
// not pass for the alert itself (HIG, privacy › pre-alert screens). A refusal
// says so in the user's language, and the button asks again. On the iPhone and
// the iPad it opens over Home at the first Connect, which goes on once the VPN
// is allowed (VPN4TVHomeView); on Apple TV and the Mac it is the first screen
// after the data notice, and Home (with its onboarding) follows.
@MainActor
public struct VPN4TVAllowVPNView: View {
    @State private var installing = false
    @State private var failure: String?

    private let callback: () async -> Void

    public init(_ callback: @escaping () async -> Void) {
        self.callback = callback
    }

    public var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 20) {
                    Spacer(minLength: 0)
                    // VPN4TV: the task, not the app's name (HIG, toolbars ›
                    // titles: no title that repeats the app's name).
                    Text("VPN Permission")
                        .font(.largeTitle.bold())
                        .multilineTextAlignment(.center)
                        // The screen's title for VoiceOver's headings.
                        .accessibilityAddTraits(.isHeader)
                    Text("To connect, VPN4TV needs your permission to add a VPN configuration. The system will ask you once.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button {
                        Task { await allow() }
                    } label: {
                        HStack(spacing: 8) {
                            if installing {
                                ProgressView()
                            }
                            Text("Continue")
                        }
                        .font(.headline)
                        .frame(maxWidth: 280)
                        .padding(.vertical, 14)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(installing)
                    .vpn4tvReturnKey()
                    if let failure {
                        VStack(spacing: 6) {
                            // The app's red: the system's read 3.2:1 as text
                            // on the light background.
                            Text("The VPN was not allowed. Press Continue to try again.")
                                .foregroundStyle(Color.vpn4tvFailure)
                            Text(verbatim: failure)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .multilineTextAlignment(.center)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: 520)
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
        }
    }

    private func allow() async {
        installing = true
        failure = nil
        do {
            try await ExtensionProfile.install()
            await callback()
        } catch {
            failure = error.localizedDescription
            // VoiceOver hears the refusal, which appears under the button.
            VPN4TVAccessibility.announce(String(localized: "The VPN was not allowed. Press Continue to try again."))
        }
        installing = false
    }
}
