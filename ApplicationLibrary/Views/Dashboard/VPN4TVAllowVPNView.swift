import Library
import SwiftUI

// VPN4TV: the first launch, before the VPN configuration exists: what the
// permission is for and one "Allow VPN" button, in place of upstream's bare
// "Install Network Extension". A refusal says so in the user's language, and
// the button asks again. Home (and its onboarding) follows once it is allowed.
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
                    Text("VPN4TV")
                        .font(.largeTitle.bold())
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
                            Text("Allow VPN")
                        }
                        .font(.headline)
                        .frame(maxWidth: 280)
                        .padding(.vertical, 14)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(installing)
                    if let failure {
                        VStack(spacing: 6) {
                            Text("The VPN was not allowed. Press Allow VPN to try again.")
                                .foregroundStyle(.red)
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
        }
        installing = false
    }
}
