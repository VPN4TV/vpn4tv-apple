import Library
import SwiftUI

// VPN4TV: LAN import for tvOS — run a local web server, show its URL + a QR the
// user opens on a phone to paste a key/subscription (port of the Android
// LanImportScreen). The iOS/macOS analogue is PasteImportView.
@MainActor
public final class LanImportModel: ObservableObject {
    @Published var url: String?
    @Published var importedName: String?
    /// VPN4TV: the server stopped by itself (its 5 minutes, or a failure):
    /// the address is cleared and a restart offered.
    @Published var stopped = false
    /// VPN4TV: the server is up, but the TV has no Wi-Fi or Ethernet address.
    @Published var noNetwork = false
    private var server: LanImportServer?

    var isRunning: Bool { server != nil }

    func start(_ environments: ExtensionEnvironments) {
        guard server == nil, importedName == nil else { return }
        url = nil
        stopped = false
        noNetwork = false
        let server = LanImportServer { [weak self] config in
            do {
                let name = try await ManualImporter.importText(config)
                await MainActor.run {
                    self?.importedName = name
                    environments.profileUpdate.send()
                    environments.selectedProfileUpdate.send()
                }
                // VPN4TV: the imported profile is the selected one now: a running
                // tunnel switches to it, a stopped one starts with it next time.
                // Not awaited: the phone gets its answer first. Its background
                // updates are scheduled now, not from the next launch.
                Task {
                    try? await environments.applySelectedProfile()
                    await ProfileUpdateTask.scheduleAfterImport()
                }
                return (true, name)
            } catch {
                return (false, error.localizedDescription)
            }
        }
        self.server = server
        server.start(onReady: { [weak self] in
            Task { @MainActor in
                guard let self, self.server === server else { return }
                self.url = server.importURL
                self.noNetwork = self.url == nil
            }
        }, onStopped: { [weak self] in
            Task { @MainActor in
                guard let self, self.server === server else { return }
                self.server = nil
                self.url = nil
                self.stopped = true
            }
        })
    }

    func restart(_ environments: ExtensionEnvironments) {
        stop()
        start(environments)
    }

    func stop() {
        server?.stop()
        server = nil
    }
}

public struct LanImportView: View {
    @EnvironmentObject private var environments: ExtensionEnvironments
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.selection) private var selection
    @StateObject private var model = LanImportModel()
    private let onImported: (() -> Void)?

    /// VPN4TV: `onImported` takes over after a successful import (onboarding
    /// closes itself); without it the screen goes back to Home.
    public init(onImported: (() -> Void)? = nil) {
        self.onImported = onImported
    }

    public var body: some View {
        VStack(spacing: 20) {
            Text("Import over local network")
                .font(.title2).bold()
                .accessibilityAddTraits(.isHeader)
            Text("On a phone connected to the same Wi-Fi, open this address and paste your key or a link to it.")
                .font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if let name = model.importedName {
                // VPN4TV: the app's green, readable as text in the light
                // appearance too (VPN4TVBrand).
                Label(name, systemImage: "checkmark.circle.fill").foregroundStyle(Color.vpn4tvSuccess)
            } else if model.stopped {
                Text("Time is up: this address no longer works.")
                    .font(.headline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button {
                    model.restart(environments)
                } label: {
                    Label("Start again", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderedProminent)
            } else if model.noNetwork {
                Text("No local network. Connect the TV to Wi-Fi or Ethernet and try again.")
                    .font(.headline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button {
                    model.restart(environments)
                } label: {
                    Label("Try again", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderedProminent)
            } else if let url = model.url {
                HStack(alignment: .center, spacing: 40) {
                    ExternalQRCodeView(
                        content: url,
                        foregroundColor: CGColor(gray: 0, alpha: 1),
                        backgroundColor: CGColor(gray: 1, alpha: 1)
                    )
                    .frame(width: 260, height: 260)
                    VStack(spacing: 8) {
                        Text("Open on your phone").font(.headline).foregroundStyle(.secondary)
                        Text(verbatim: url).font(.system(.title3, design: .monospaced))
                    }
                }
            } else {
                ProgressView()
                Text("Waiting for the local network…").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(40)
        .onAppear { model.start(environments) }
        .onDisappear { model.stop() }
        // VPN4TV: the port is not held while the app is in the background (as
        // Android ties it to the screen being started); back in the
        // foreground it opens again, with a new address.
        .onChangeCompat(of: scenePhase) { phase in
            switch phase {
            case .background:
                model.stop()
            case .active:
                if !model.isRunning, !model.stopped {
                    model.start(environments)
                }
            default:
                break
            }
        }
        .onChangeCompat(of: model.importedName) { name in
            if name != nil {
                Task {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    // VPN4TV: back to Home, where the new key is the selected one.
                    if let onImported {
                        onImported()
                    } else {
                        dismiss()
                        selection.wrappedValue = .dashboard
                    }
                }
            }
        }
    }
}
