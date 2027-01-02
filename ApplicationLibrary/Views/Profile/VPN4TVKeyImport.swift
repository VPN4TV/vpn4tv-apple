import Library
import SwiftUI
#if !os(tvOS)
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
        public static func add(_ text: String, name: String? = nil, environments: ExtensionEnvironments) async throws -> String {
            let name = try await ManualImporter.importText(text, name: name)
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

#if !os(tvOS)
    /// VPN4TV: what may be dropped as a key: a file (KeyFile), a link, or text.
    @MainActor
    enum VPN4TVKeyItems {
        /// As the Info.plists name them.
        private static let files = [UTType(importedAs: "com.wireguard.config.quick"), UTType(importedAs: "org.amnezia.AmneziaVPN.amnezia-config")]
        static let types: [UTType] = files + [.fileURL, .url, .plainText]

        /// The key in it, also inside a whole message, as a share gives it
        /// (VPN4TVShareInbox.keyText), and the name its file gives.
        static func key(from providers: [NSItemProvider]) async throws -> (name: String?, key: String)? {
            for provider in providers {
                if let url = await url(of: provider), url.isFileURL {
                    return try KeyFile.read(url)
                }
                for type in files where provider.hasItemConformingToTypeIdentifier(type.identifier) {
                    if let data = await data(of: provider, type) {
                        return try KeyFile.read(data, named: ((provider.suggestedName ?? "") as NSString).deletingPathExtension)
                    }
                }
            }
            return await VPN4TVShareInbox.text(from: providers).map { (nil, VPN4TVShareInbox.keyText(in: $0).text) }
        }

        private static func url(of provider: NSItemProvider) async -> URL? {
            guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { return nil }
            return await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
            }
        }

        private static func data(of provider: NSItemProvider, _ type: UTType) async -> Data? {
            await withCheckedContinuation { continuation in
                provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in continuation.resume(returning: data) }
            }
        }
    }

    public extension View {
        /// VPN4TV: a file, text or a link dropped here, from Telegram, Notes,
        /// Safari or Files beside VPN4TV on the iPad and the Mac, or dragged on
        /// the iPhone, is given to `onKey` to be added, with the name its file
        /// gives (HIG, drag and drop: support it throughout; entering data: let
        /// people drop data). While it hovers, the place is outlined and says
        /// what letting go does. `isAvailable` must not change for a view (it
        /// changes the view's structure); `isBusy` turns drops away while a key
        /// is being added.
        func vpn4tvKeyDrop(isAvailable: Bool = true, isBusy: Bool, onKey: @escaping (_ key: String, _ name: String?) -> Void) -> some View {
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
        let onKey: (String, String?) -> Void
        @State private var targeted = false
        @State private var alert: AlertState?

        func body(content: Content) -> some View {
            if isAvailable {
                content
                    .onDrop(of: VPN4TVKeyItems.types, isTargeted: $targeted) { providers in
                        guard !isBusy, !providers.isEmpty else { return false }
                        Task { @MainActor in
                            do {
                                if let dropped = try await VPN4TVKeyItems.key(from: providers) {
                                    onKey(dropped.key, dropped.name)
                                }
                            } catch {
                                alert = AlertState(action: "read imported profile file", error: error)
                            }
                        }
                        return true
                    }
                    .alert($alert)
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
