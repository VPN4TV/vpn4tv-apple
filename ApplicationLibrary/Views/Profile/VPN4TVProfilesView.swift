import Library
import SwiftUI

// VPN4TV: the subscriptions screen, as Android's ProfilesScreen, opened from the
// subscription name on Home: every profile with its server's host, the selected
// one ticked. A tap selects it (a connected tunnel switches at once); each one
// can be updated, renamed and deleted: on iOS from the row's own actions button
// (and by swipe or the context menu), on the Mac by swipe or the context menu,
// on tvOS from the menu of a long press. Renaming opens inside this sheet's
// navigation, not as a second sheet over it (on the Mac, its own sheet).
// Deleting takes its config, sidecars and kept state along (ProfileRemover).
@MainActor
public struct VPN4TVProfilesView: View {
    @EnvironmentObject private var environments: ExtensionEnvironments
    @State private var profiles: [Profile] = []
    @State private var selectedID: Int64 = -1
    @State private var updatingID: Int64?
    @State private var renaming: Profile?
    @State private var alert: AlertState?

    public init() {}

    public var body: some View {
        content
            .navigationTitle("Keys")
            .alert($alert)
        #if os(macOS)
            .sheet(item: $renaming) { profile in
                NavigationStackCompat {
                    RenameProfileView(name: profile.name) { name in
                        await rename(profile, to: name)
                    }
                }
                .frame(minWidth: 360, minHeight: 200)
            }
        #else
            // HIG, sheets: one sheet at a time; Back returns to the keys.
            .pushDestination(item: $renaming) { profile in
                RenameProfileView(name: profile.name) { name in
                    await rename(profile, to: name)
                }
            }
        #endif
            .task { await reload() }
            .onReceive(environments.profileUpdate) { _ in Task { await reload() } }
    }

    @ViewBuilder private var content: some View {
        if profiles.isEmpty {
            Text("No keys yet. Add a key via Telegram on the home screen.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            #if os(tvOS)
                // Buttons in a row of a tvOS List do not take the focus one by
                // one: a plain stack of rows, each its own focus section.
                ScrollView {
                    LazyVStack(spacing: 16) {
                        ForEach(profiles, id: \.mustID) { profile in
                            tvRow(profile)
                        }
                        // What the long press does (HIG, remotes: show what a
                        // gesture does).
                        Text("Hold the select button on a key to update, rename or delete it.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 8)
                    }
                    .padding(.horizontal, 80)
                    .padding(.vertical, 24)
                }
            #else
                List {
                    ForEach(profiles, id: \.mustID) { profile in
                        HStack(spacing: 4) {
                            Button {
                                select(profile)
                            } label: {
                                rowLabel(profile)
                            }
                            .buttonStyle(.plain)
                            // The tick is for the eye; VoiceOver hears «selected».
                            .accessibilityAddTraits(profile.id == selectedID ? .isSelected : [])
                            #if os(iOS)
                                actionsButton(profile)
                            #endif
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button {
                                confirmDelete(profile)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            .tint(.red)
                            Button {
                                renaming = profile
                            } label: {
                                Label("Rename", systemImage: "pencil")
                            }
                        }
                        .contextMenu { menuItems(profile) }
                    }
                }
            #endif
        }
    }

    private func rowLabel(_ profile: Profile) -> some View {
        HStack(spacing: 12) {
            // VPN4TV: the tick as in the server list: in front, in the tint,
            // not green (green says «connected» and «fast» elsewhere).
            SelectionCheckmark(isSelected: profile.id == selectedID)
            VStack(alignment: .leading, spacing: 2) {
                // The whole name over two lines before it is cut: no other
                // screen shows it (HIG, typography › Dynamic Type).
                Text(verbatim: profile.name)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                if let host = host(of: profile) {
                    Text(verbatim: host)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if updatingID != nil, updatingID == profile.id {
                ProgressView()
            }
        }
        .contentShape(Rectangle())
    }

    #if os(iOS)
        /// VPN4TV: the key's actions without a hidden gesture (HIG, accessibility
        /// › mobility: alternatives to gestures; context menus: their items in
        /// the main interface too): the same menu as the long press, 44 pt.
        private func actionsButton(_ profile: Profile) -> some View {
            Menu {
                menuItems(profile)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text(String(format: String(localized: "Actions for the key %@"), profile.name)))
        }
    #endif

    #if os(tvOS)
        // The row is one button: a tap selects, a long press opens the menu
        // (update, rename, delete). Icon buttons beside the row read badly
        // across a room, and tvOS lights a whole row in focus (HIG, lists).
        private func tvRow(_ profile: Profile) -> some View {
            Button {
                select(profile)
            } label: {
                rowLabel(profile)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityAddTraits(profile.id == selectedID ? .isSelected : [])
            .contextMenu { menuItems(profile) }
        }
    #endif

    @ViewBuilder private func menuItems(_ profile: Profile) -> some View {
        // Hidden, not dimmed, while a key is being updated (HIG, menus).
        if canUpdate(profile), updatingID == nil {
            Button {
                update(profile)
            } label: {
                Label("Update key", systemImage: "arrow.clockwise")
            }
        }
        Button {
            renaming = profile
        } label: {
            Label("Rename", systemImage: "pencil")
        }
        Button(role: .destructive) {
            confirmDelete(profile)
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    private func canUpdate(_ profile: Profile) -> Bool {
        profile.type == .remote && profile.remoteURL?.isEmpty == false
    }

    private func host(of profile: Profile) -> String? {
        guard profile.type == .remote, let url = profile.remoteURL, let host = URL(string: url)?.host, !host.isEmpty else { return nil }
        return host
    }

    // MARK: - actions

    private func reload() async {
        let list = (try? await ProfileManager.list()) ?? []
        let selected = await SharedPreferences.selectedProfileID.get()
        profiles = list
        selectedID = list.contains(where: { $0.id == selected }) ? selected : (list.first?.id ?? -1)
    }

    /// As the Home picker did: the stored selection, then the tunnel.
    private func select(_ profile: Profile) {
        guard let id = profile.id, id != selectedID else { return }
        selectedID = id
        Task {
            await SharedPreferences.selectedProfileID.set(id)
            environments.selectedProfileUpdate.send()
            do {
                try await environments.applySelectedProfile()
            } catch {
                alert = AlertState(action: "reload service", error: error)
            }
        }
    }

    private func update(_ profile: Profile) {
        guard updatingID == nil, let id = profile.id else { return }
        updatingID = id
        Task {
            do {
                let result = try await SubscriptionUpdater.update(profile)
                // Only the selected profile runs in the tunnel.
                if result.changed, await SharedPreferences.selectedProfileID.get() == id {
                    do {
                        try await environments.applySelectedProfile()
                    } catch {
                        alert = AlertState(action: "reload service", error: error)
                    }
                }
                // VPN4TV: the row's spinner just stops; VoiceOver says so, as
                // Home does after its Update key.
                VPN4TVAccessibility.announce(String(localized: "Key updated"))
            } catch {
                alert = AlertState(action: "update subscription", error: error)
            }
            updatingID = nil
            environments.profileUpdate.send()
        }
    }

    private func confirmDelete(_ profile: Profile) {
        alert = AlertState(
            title: String(format: String(localized: "Delete %@?"), profile.name),
            message: String(localized: "The key is removed from this device. You can add it again via Telegram."),
            primaryButton: .destructive(String(localized: "Delete")) {
                Task { await delete(profile) }
            },
            secondaryButton: .cancel()
        )
    }

    private func delete(_ profile: Profile) async {
        do {
            let outcome = try await ProfileRemover.remove(profile)
            environments.profileUpdate.send()
            if outcome.selectionChanged {
                environments.selectedProfileUpdate.send()
                // VPN4TV: the selection moved to another profile, or there is
                // none: the tunnel follows (reload, or stop with nothing left).
                if outcome.remaining > 0 {
                    try await environments.applySelectedProfile()
                } else {
                    try await environments.applyNoProfile()
                }
            }
        } catch {
            alert = AlertState(action: "delete profile", error: error)
        }
        await reload()
    }

    private func rename(_ profile: Profile, to name: String) async {
        do {
            try await ProfileRemover.rename(profile, to: name)
            environments.profileUpdate.send()
        } catch {
            alert = AlertState(action: "rename profile", error: error)
        }
        await reload()
    }
}

// VPN4TV: a name field on its own screen, pushed inside the Keys sheet (an
// alert is for what needs attention, not for typing, and takes no text field
// before iOS 16). iPhone and iPad: Back on the left, Save on the right as the
// bar's confirm button (HIG, sheets › iOS: the next step of a sheet); tvOS:
// Save in the content, the remote's Back to leave; the Mac: its own sheet with
// Cancel.
private struct RenameProfileView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var saving = false
    private let onSave: (String) async -> Void

    init(name: String, onSave: @escaping (String) async -> Void) {
        _name = State(initialValue: name)
        self.onSave = onSave
    }

    private var trimmed: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSave: Bool {
        !saving && !trimmed.isEmpty
    }

    private func save() {
        guard canSave else { return }
        saving = true
        Task {
            await onSave(trimmed)
            dismiss()
        }
    }

    var body: some View {
        FormView {
            Section {
                TextField("Name", text: $name, prompt: Text("Required"))
                    .autocorrectionDisabled(true)
                #if os(iOS)
                    .submitLabel(.done)
                    .onSubmit(save)
                #endif
            }
            #if !os(iOS)
                Section {
                    FormButton {
                        save()
                    } label: {
                        Label("Save", systemImage: "checkmark")
                    }
                    .disabled(!canSave)
                }
            #endif
        }
        .navigationTitle("Rename")
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    saveButton
                        .disabled(!canSave)
                }
            }
        #elseif os(macOS)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        #elseif os(tvOS)
            // As every pushed page on the TV (FormNavigationLink).
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    BackButton()
                }
            }
        #endif
    }

    #if os(iOS)
        @ViewBuilder private var saveButton: some View {
            if #available(iOS 26.0, *) {
                Button(role: .confirm, action: save)
            } else {
                Button("Save", action: save)
            }
        }
    #endif
}
