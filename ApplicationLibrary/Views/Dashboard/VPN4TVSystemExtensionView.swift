#if os(macOS)
    import AppKit
    import Library
    import SwiftUI

    // VPN4TV: the first screen of the build from our site (the DMG): outside the
    // App Store macOS lets a VPN in only as a system extension, which the person
    // allows once in System Settings. This says so before the system does (HIG,
    // privacy › pre-alert screens), opens the page with the switch and goes on
    // by itself once it is on. After VPN4TVAllowVPNView, in place of upstream's
    // bare «Install System Extension».
    @MainActor
    struct VPN4TVSystemExtensionView: View {
        private enum Step {
            case start
            /// macOS has the request and waits for the switch in its settings.
            case waiting
            case restart
        }

        @State private var step = Step.start
        @State private var working = false
        @State private var failure: String?
        private let callback: () async -> Void

        init(_ callback: @escaping () async -> Void) {
            self.callback = callback
        }

        var body: some View {
            GeometryReader { proxy in
                ScrollView {
                    VStack(spacing: 20) {
                        Spacer(minLength: 0)
                        Text("System Extension")
                            .font(.largeTitle.bold())
                            .accessibilityAddTraits(.isHeader)
                        explanation
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        if step != .restart {
                            button
                        }
                        if step == .waiting {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("This screen goes on by itself.")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if let failure {
                            Text(verbatim: failure)
                                .font(.footnote)
                                .foregroundStyle(Color.vpn4tvFailure)
                                .multilineTextAlignment(.center)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: 520)
                    .padding(24)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
            }
            .task(id: step) {
                // The switch is turned on in another program: nothing tells of it.
                while step == .waiting, !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 2 * NSEC_PER_SEC)
                    if await SystemExtension.isInstalled() {
                        await callback()
                        return
                    }
                }
            }
        }

        private var explanation: Text {
            switch step {
            case .start:
                return Text("Outside the App Store, a VPN on the Mac works through a system extension. macOS asks you to allow it once.")
            case .waiting:
                if #available(macOS 15.0, *) {
                    return Text("Turn on VPN4TV in System Settings: General › Login Items & Extensions › Network Extensions.")
                }
                return Text("Allow VPN4TV in System Settings: Privacy & Security.")
            case .restart:
                return Text("Restart the Mac to finish the installation.")
            }
        }

        private var button: some View {
            Button {
                if step == .waiting {
                    Self.openSettings()
                } else {
                    Task { await install() }
                }
            } label: {
                HStack(spacing: 8) {
                    if working {
                        ProgressView().controlSize(.small)
                    }
                    step == .waiting ? Text("Open System Settings") : Text("Continue")
                }
                .font(.headline)
                .frame(maxWidth: 280)
                .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(working)
            .keyboardShortcut(.defaultAction)
        }

        private func install() async {
            working = true
            failure = nil
            do {
                // Nil: macOS waits for the person's leave.
                let result = try await SystemExtension.install()
                if result == .willCompleteAfterReboot {
                    step = .restart
                } else if await SystemExtension.isInstalled() {
                    await callback()
                } else {
                    step = .waiting
                }
            } catch {
                failure = error.localizedDescription
                VPN4TVAccessibility.announce(error.localizedDescription)
            }
            working = false
        }

        private static func openSettings() {
            let page = if #available(macOS 15.0, *) {
                "x-apple.systempreferences:com.apple.ExtensionsPreferences?extensionPointIdentifier=com.apple.system_extension.network_extension.extension-point"
            } else {
                "x-apple.systempreferences:com.apple.preference.security?General"
            }
            if let url = URL(string: page) {
                NSWorkspace.shared.open(url)
            }
        }
    }
#endif
