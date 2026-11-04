import Library
import SwiftUI

// VPN4TV: LAN import for tvOS — run a local web server, show its URL + a QR the
// user opens on a phone to paste a key/subscription (port of the Android
// LanImportScreen). The iOS/macOS analogue is PasteImportView.
@MainActor
public final class LanImportModel: ObservableObject {
    @Published var url: String?
    @Published var importedName: String?
    private var server: LanImportServer?

    func start(_ environments: ExtensionEnvironments) {
        guard server == nil else { return }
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
        server.start { [weak self] in
            Task { @MainActor in self?.url = server.importURL }
        }
    }

    func stop() {
        server?.stop()
        server = nil
    }
}

public struct LanImportView: View {
    @EnvironmentObject private var environments: ExtensionEnvironments
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = LanImportModel()

    public init() {}

    public var body: some View {
        VStack(spacing: 20) {
            Text("Import over local network")
                .font(.title2).bold()
            Text("On a phone connected to the same Wi-Fi, open this address and paste your key or subscription.")
                .font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if let name = model.importedName {
                Label(name, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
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
        .onChangeCompat(of: model.importedName) { name in
            if name != nil {
                Task { try? await Task.sleep(nanoseconds: 1_500_000_000); dismiss() }
            }
        }
    }
}
