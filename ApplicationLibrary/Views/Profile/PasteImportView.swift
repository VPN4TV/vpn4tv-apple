import Library
import SwiftUI

// VPN4TV: manual import for iOS/macOS — paste a subscription link or proxy
// key(s) into a field. The tvOS analogue is LanImportView (web form).
#if !os(tvOS)
public struct PasteImportView: View {
    @EnvironmentObject private var environments: ExtensionEnvironments
    @Environment(\.dismiss) private var dismiss
    @Environment(\.selection) private var selection
    @State private var text = ""
    @State private var importing = false
    @State private var errorText: String?
    private let onImported: (() -> Void)?

    /// VPN4TV: `onImported` takes over after a successful import (onboarding
    /// closes itself); without it the screen goes back to Home.
    public init(onImported: (() -> Void)? = nil) {
        self.onImported = onImported
    }

    public var body: some View {
        FormView {
            Section {
                TextEditor(text: $text)
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 120)
                    .autocorrectionDisabled(true)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
            } header: {
                Text("Paste a key link (https://…) or a server key (vless:// / vmess:// / trojan:// / ss://). Multiple lines allowed.")
            }
            if let errorText {
                Text(verbatim: errorText).foregroundStyle(.red).font(.footnote)
            }
            Section {
                FormButton {
                    doImport()
                } label: {
                    HStack {
                        Label("Import", systemImage: "square.and.arrow.down")
                        if importing { Spacer(); ProgressView() }
                    }
                }
                .disabled(importing || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .navigationTitle("Import from link or key")
    }

    private func doImport() {
        importing = true
        errorText = nil
        Task {
            do {
                _ = try await ManualImporter.importText(text)
                environments.profileUpdate.send()
                environments.selectedProfileUpdate.send()
                // VPN4TV: the imported profile is the selected one now: a running
                // tunnel switches to it, a stopped one starts with it next time.
                try? await environments.applySelectedProfile()
                await ProfileUpdateTask.scheduleAfterImport()
                importing = false
                if let onImported {
                    onImported()
                } else {
                    dismiss()
                    selection.wrappedValue = .dashboard
                }
            } catch {
                errorText = error.localizedDescription
                importing = false
            }
        }
    }
}

#endif
