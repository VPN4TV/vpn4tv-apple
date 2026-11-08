import Library
import SwiftUI

// VPN4TV: manual import for iOS/macOS — paste a subscription link or proxy
// key(s) into a field. The tvOS analogue is LanImportView (web form). On the
// iPhone and the iPad the field has the keyboard for addresses and says what
// it holds while it is typed (HIG, entering data: validate dynamically; text
// views: the fitting keyboard): «Найдено серверов: 3», the key's link, or
// «Это не похоже на ключ», and Add waits for a key.
#if !os(tvOS)
public struct PasteImportView: View {
    @EnvironmentObject private var environments: ExtensionEnvironments
    @Environment(\.dismiss) private var dismiss
    @Environment(\.selection) private var selection
    @State private var text: String
    @State private var importing = false
    @State private var errorText: String?
    #if os(iOS)
        /// VPN4TV: the key added or not, felt (VPN4TVHaptics).
        @State private var haptic = VPN4TVHapticTrigger()
        /// What the field holds, read again when it changes (not while a key
        /// is being added: the field is locked then).
        @State private var preview: ManualImporter.Preview
    #endif
    private let onImported: (() -> Void)?

    /// VPN4TV: `onImported` takes over after a successful import (onboarding
    /// closes itself); without it the screen goes back to Home. `text` fills
    /// the field (the keys' Paste button with what was not a key).
    public init(text: String = "", onImported: (() -> Void)? = nil) {
        _text = State(initialValue: text)
        #if os(iOS)
            _preview = State(initialValue: ManualImporter.preview(text))
        #endif
        self.onImported = onImported
    }

    private var canImport: Bool {
        #if os(iOS)
            !importing && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && preview != .notAKey
        #else
            !importing && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        #endif
    }

    public var body: some View {
        FormView {
            #if os(iOS)
                Section {
                    editor
                } header: {
                    instruction
                } footer: {
                    previewLabel
                }
            #else
                Section {
                    editor
                } header: {
                    instruction
                }
            #endif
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
                .vpn4tvReturnKey()
            }
        }
        // VPN4TV: a title under 15 characters (HIG, toolbars › titles):
        // «Импорт по ссылке или ключу» was cut off at the default text size;
        // the Settings row keeps the longer name.
        .navigationTitle("Import Key")
        #if os(iOS)
            .vpn4tvHaptics(haptic)
            .onChangeCompat(of: text) { newText in
                preview = ManualImporter.preview(newText)
                // The error was about the text before.
                errorText = nil
            }
        #endif
    }

    private var editor: some View {
        TextEditor(text: $text)
            .font(.system(.body, design: .monospaced))
            .frame(minHeight: 120)
            .autocorrectionDisabled(true)
        #if os(iOS)
            .textInputAutocapitalization(.never)
            .keyboardType(.URL)
            .disabled(importing)
        #endif
            // VPN4TV: the field's name for VoiceOver; the instruction
            // above it is the section's header, not its label.
            .accessibilityLabel(Text("Key or Link"))
    }

    private var instruction: some View {
        Text("Paste a key link (https://…) or a server key (vless:// / vmess:// / trojan:// / ss://). Multiple lines allowed.")
    }

    #if os(iOS)
        /// What the field holds: the servers found (the app's green), the
        /// key's link (its servers come once it is added), or not a key (the
        /// app's red); nothing while it is empty.
        @ViewBuilder private var previewLabel: some View {
            switch preview {
            case .empty:
                EmptyView()
            case let .servers(count):
                Label("Servers found: \(count)", systemImage: "checkmark.circle")
                    .foregroundStyle(Color.vpn4tvSuccess)
            case let .link(host):
                Label("Key link: \(host)", systemImage: "link")
                    .foregroundStyle(Color.secondary)
            case .notAKey:
                Label("This doesn't look like a key", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Color.vpn4tvFailure)
            }
        }
    #endif

    private func doImport() {
        importing = true
        errorText = nil
        Task {
            do {
                // VPN4TV: as every key added from text (VPN4TVKeyImport): the
                // new key selected, a running tunnel switched to it.
                try await VPN4TVKeyImport.add(text, environments: environments)
                #if os(iOS)
                    // VPN4TV: played while this screen is still there to
                    // play it, a moment before it goes.
                    haptic.play(.success)
                    try? await Task.sleep(nanoseconds: 150 * NSEC_PER_MSEC)
                #endif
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
                #if os(iOS)
                    haptic.play(.error)
                #endif
            }
        }
    }
}

#endif
