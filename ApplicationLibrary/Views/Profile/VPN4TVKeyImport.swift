import Library
import SwiftUI
#if os(iOS)
    import UniformTypeIdentifiers
#endif

#if !os(tvOS)
    /// VPN4TV: a key added from text, as the paste screen adds it: by the
    /// shared import (ManualImporter: a link fetched, server keys read), the
    /// lists told, the new key selected and a running tunnel switched to it,
    /// its updates scheduled. The paste screen, a key dropped on the key list
    /// or on Home on the iPad, the keys' Paste button and a key shared from
    /// another app (VPN4TVShareInbox) all go this way.
    @MainActor
    public enum VPN4TVKeyImport {
        @discardableResult
        public static func add(_ text: String, environments: ExtensionEnvironments) async throws -> String {
            let name = try await ManualImporter.importText(text)
            environments.profileUpdate.send()
            environments.selectedProfileUpdate.send()
            // The imported key is the selected one now: a running tunnel
            // switches to it, a stopped one starts with it next time.
            try? await environments.applySelectedProfile()
            await ProfileUpdateTask.scheduleAfterImport()
            return name
        }
    }
#endif

#if os(iOS)
    /// VPN4TV: what may be dropped as a key: a link, or text.
    enum VPN4TVKeyItems {
        static let types: [UTType] = [.url, .plainText]
    }

    public extension View {
        /// VPN4TV: text or a link dropped here, from Telegram, Notes or Safari
        /// beside VPN4TV on the iPad, or dragged on the iPhone, is given to
        /// `onKey` to be added (HIG, drag and drop: support it throughout;
        /// entering data: let people drop data): the key in it, also inside a
        /// whole message (VPN4TVShareInbox.keyText), as a share gives it.
        /// While it hovers, the place is outlined and says what letting go
        /// does. `isAvailable` must not change for a view (it changes the
        /// view's structure); `isBusy` turns drops away while a key is being
        /// added.
        func vpn4tvKeyDrop(isAvailable: Bool = true, isBusy: Bool, onKey: @escaping (String) -> Void) -> some View {
            modifier(KeyDropModifier(isAvailable: isAvailable, isBusy: isBusy, onKey: onKey))
        }

        /// VPN4TV: «Добавление ключа…» over the screen while a dropped or
        /// pasted key is being added.
        func vpn4tvAddingKey(_ isAdding: Bool) -> some View {
            overlay(alignment: .bottom) {
                if isAdding {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Adding the key…")
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 24)
                    .accessibilityElement(children: .combine)
                    .transition(.opacity)
                }
            }
        }
    }

    private struct KeyDropModifier: ViewModifier {
        let isAvailable: Bool
        let isBusy: Bool
        let onKey: (String) -> Void
        @State private var targeted = false

        func body(content: Content) -> some View {
            if isAvailable {
                content
                    .onDrop(of: VPN4TVKeyItems.types, isTargeted: $targeted) { providers in
                        guard !isBusy, !providers.isEmpty else { return false }
                        Task { @MainActor in
                            if let text = await VPN4TVShareInbox.text(from: providers) {
                                onKey(VPN4TVShareInbox.keyText(in: text).text)
                            }
                        }
                        return true
                    }
                    .overlay {
                        if targeted, !isBusy {
                            dropHint
                        }
                    }
            } else {
                content
            }
        }

        private var dropHint: some View {
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(.tint, lineWidth: 3)
                    .background(.tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                Label("Drop to add the key", systemImage: "plus.circle")
                    .font(.headline)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(.regularMaterial, in: Capsule())
            }
            .padding(8)
            .allowsHitTesting(false)
        }
    }
#endif
