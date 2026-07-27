import ApplicationLibrary
import Libbox
import SwiftUI

// VPN4TV: the upstream Runestone/Ghostty editors were removed. This is a plain
// monospaced TextEditor with libbox validation + format, keeping the same
// interface (text: Binding<String>, isEditable: Bool) so all callers are intact.
struct ProfileEditorWrapperView: View {
    @Binding var text: String
    let isEditable: Bool

    @State private var configurationError: String?
    @State private var validationTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))
                .disabled(!isEditable)
                .autocorrectionDisabled(true)
                .textInputAutocapitalization(.never)

            if isEditable {
                HStack(spacing: 8) {
                    if let configurationError {
                        Text(configurationError)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .lineLimit(2)
                        Button {
                            self.configurationError = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                    Button("Format") { formatConfiguration() }
                }
                .padding(8)
            }
        }
        .onChangeCompat(of: text) {
            if isEditable {
                scheduleValidation()
            }
        }
    }

    private func scheduleValidation() {
        configurationError = nil
        validationTask?.cancel()
        validationTask = Task {
            try? await Task.sleep(nanoseconds: 2 * NSEC_PER_SEC)
            guard !Task.isCancelled else { return }
            await checkConfiguration()
        }
    }

    private func checkConfiguration() async {
        let content = text
        if content.isEmpty {
            return
        }
        var error: NSError?
        LibboxCheckConfig(content, &error)
        if let error {
            configurationError = error.localizedDescription
        } else {
            configurationError = nil
        }
    }

    private func formatConfiguration() {
        let content = text
        if content.isEmpty {
            return
        }
        var error: NSError?
        let result = LibboxFormatConfig(content, &error)
        if let error {
            configurationError = error.localizedDescription
            return
        }
        if let formatted = result?.value, formatted != content {
            text = formatted
        }
    }
}
