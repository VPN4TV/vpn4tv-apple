import Library
import SwiftUI

// VPN4TV: onboarding screen — show a QR to the Telegram bot + a typing code,
// poll the backend, and save the pushed config as the active profile.
public struct VPN4TVOnboardingView: View {
    @EnvironmentObject private var environments: ExtensionEnvironments
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var viewModel = VPN4TVOnboardingViewModel()

    public init() {}

    private var qr: some View {
        ExternalQRCodeView(
            content: viewModel.telegramURL,
            foregroundColor: CGColor(gray: 0, alpha: 1),
            backgroundColor: CGColor(gray: 1, alpha: 1)
        )
    }

    private var codeText: some View {
        Text(verbatim: viewModel.codeDisplay)
            .font(.system(.title, design: .monospaced))
            .fontWeight(.bold)
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Text("Add Subscription")
                    .font(.title2).fontWeight(.bold)
                Text("Scan the QR in Telegram, or send the code to @VPN4TV_Bot.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                #if os(tvOS)
                    HStack(alignment: .center, spacing: 40) {
                        qr.frame(width: 300, height: 300)
                        VStack(spacing: 12) {
                            Text("Your code").font(.headline).foregroundStyle(.secondary)
                            codeText
                        }
                    }
                #else
                    codeText
                    Link(destination: URL(string: viewModel.telegramDeepLink)!) {
                        Label("Open Telegram", systemImage: "paperplane.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    Link(destination: URL(string: viewModel.telegramProxyURL)!) {
                        Label("Telegram won't open? Use our proxy", systemImage: "shield.lefthalf.filled")
                    }
                    .buttonStyle(.bordered)
                    .font(.footnote)
                    qr.frame(width: 200, height: 200)
                #endif

                if !viewModel.userName.isEmpty {
                    Label(viewModel.userName, systemImage: "person.crop.circle.badge.checkmark")
                        .foregroundStyle(.green)
                }
                if !viewModel.statusText.isEmpty {
                    Text(verbatim: viewModel.statusText).font(.footnote).foregroundStyle(.secondary)
                }
                if let err = viewModel.errorText {
                    Text(verbatim: err).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
                }
                if viewModel.showLanFallback {
                    Text("Can't reach the server? Import a profile from a nearby device or a file instead.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                ProgressView().padding(.top, 8)
            }
            .padding()
        }
        .onAppear { viewModel.start(extensionProfile: environments.extensionProfile) }
        .onDisappear { viewModel.stop() }
        .onChangeCompat(of: viewModel.isDone) { done in
            guard done else { return }
            // VPN4TV: the new profile is the selected one: saved start options
            // for a start by the system (the tunnel was stopped for the poll);
            // its background updates are scheduled now.
            Task {
                try? await environments.applySelectedProfile()
                await ProfileUpdateTask.scheduleAfterImport()
            }
            dismiss()
        }
        .onChangeCompat(of: scenePhase) { phase in if phase == .active { viewModel.pokeOnResume() } }
    }
}
