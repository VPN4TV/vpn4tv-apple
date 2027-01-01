#if os(macOS)

    import AppKit
    import Library
    import SwiftUI

    public struct UpdateSheet: View {
        @ObservedObject var updateManager: UpdateManager
        @EnvironmentObject private var environments: ExtensionEnvironments

        public init(updateManager: UpdateManager) {
            self.updateManager = updateManager
        }

        private var total: Int64 { updateManager.updateInfo?.fileSize ?? 0 }

        private var fraction: Double {
            total > 0 ? min(1, Double(updateManager.downloadedBytes) / Double(total)) : 0
        }

        private func size(_ bytes: Int64) -> String {
            bytes.formatted(.byteCount(style: .file, allowedUnits: .mb, spellsOutZero: false))
        }

        public var body: some View {
            VStack(spacing: 16) {
                Text("Check Update")
                    .font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("New version available: \(updateManager.updateInfo?.versionName ?? "")")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let releaseNotes = updateManager.updateInfo?.releaseNotes, !releaseNotes.isEmpty {
                    ScrollView {
                        Text(verbatim: releaseNotes)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 300)
                }

                if updateManager.isDownloading {
                    if updateManager.isInstalling {
                        ProgressView()
                            .progressViewStyle(.linear)
                    } else {
                        ProgressView(value: fraction) {
                            EmptyView()
                        } currentValueLabel: {
                            Text(verbatim: "\(size(updateManager.downloadedBytes)) / \(size(total))")
                                .monospacedDigit()
                        }
                    }
                }

                HStack(spacing: 12) {
                    if let releaseURL = updateManager.updateInfo?.releaseURL,
                       let url = URL(string: releaseURL)
                    {
                        Button("View Release") {
                            NSWorkspace.shared.open(url)
                        }
                    }

                    Spacer()

                    Button("Cancel", role: .cancel) {
                        updateManager.cancel()
                        updateManager.dismissUpdateSheet()
                    }
                    .keyboardShortcut(.escape, modifiers: [])
                    .disabled(updateManager.isInstalling)

                    Button("Update") {
                        updateManager.downloadAndInstall(environments: environments)
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(updateManager.isDownloading)
                }
            }
            .padding(20)
            .frame(minWidth: 480)
            .interactiveDismissDisabled(updateManager.isDownloading)
            .alert($updateManager.alert)
        }
    }

#endif
