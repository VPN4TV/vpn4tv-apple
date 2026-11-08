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

    private var canImport: Bool {
        !importing && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
                    // VPN4TV: the field's name for VoiceOver; the instruction
                    // above it is the section's header, not its label.
                    .accessibilityLabel(Text("Key or link"))
            } header: {
                Text("Paste a key link (https://…) or a server key (vless:// / vmess:// / trojan:// / ss://). Multiple lines allowed.")
            }
            if let errorText {
                // VPN4TV: the app's red: the system's read 3.6:1 as small
                // text on the light row.
                Text(verbatim: errorText).foregroundStyle(Color.vpn4tvFailure).font(.footnote)
            }
            Section {
                FormButton {
                    doImport()
                } label: {
                    HStack {
                        // VPN4TV: a verb (HIG, writing: buttons are verbs),
                        // not the noun «Импорт».
                        Label("Add", systemImage: "square.and.arrow.down")
                        if importing { Spacer(); ProgressView() }
                    }
                    // VPN4TV: dimmed while there is nothing to import, in the
                    // tint when there is: the row kept the colours of a working
                    // one, white text and a blue symbol (HIG, color: one look
                    // per state).
                    .foregroundStyle(canImport ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.secondary))
                }
                .disabled(!canImport)
            }
        }
        // VPN4TV: a title under 15 characters (HIG, toolbars › titles):
        // «Импорт по ссылке или ключу» was cut off at the default text size;
        // the Settings row keeps the longer name.
        .navigationTitle("Import key")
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
