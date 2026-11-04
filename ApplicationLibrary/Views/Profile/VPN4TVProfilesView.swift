import Library
import SwiftUI

// VPN4TV: the subscriptions screen, as Android's ProfilesScreen, opened from the
// subscription name on Home: every profile with its server's host, the selected
// one ticked. A tap selects it (a connected tunnel switches at once); each one
// can be updated, renamed and deleted: on iOS and the Mac by swipe or the
// context menu, on tvOS with the buttons of its row. Deleting takes its config,
// sidecars and kept state along (ProfileRemover).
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
            .navigationTitle("Subscriptions")
            .alert($alert)
            .sheet(item: $renaming) { profile in
                NavigationStackCompat {
                    RenameProfileView(name: profile.name) { name in
                        await rename(profile, to: name)
                    }
                }
                #if os(macOS)
                .frame(minWidth: 360, minHeight: 200)
                #endif
            }
            .task { await reload() }
            .onReceive(environments.profileUpdate) { _ in Task { await reload() } }
    }

    @ViewBuilder private var content: some View {
        if profiles.isEmpty {
            Text("No subscriptions yet. Add a key via Telegram on the home screen.")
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
                    }
                    .padding(.horizontal, 80)
                    .padding(.vertical, 24)
                }
            #else
                List {
                    ForEach(profiles, id: \.mustID) { profile in
                        Button {
                            select(profile)
                        } label: {
                            rowLabel(profile)
                        }
                        .buttonStyle(.plain)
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
            Image(systemName: "checkmark")
                .foregroundStyle(.green)
                .opacity(profile.id == selectedID ? 1 : 0)
                .accessibilityHidden(profile.id != selectedID)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: profile.name)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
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

    #if os(tvOS)
        private func tvRow(_ profile: Profile) -> some View {
            HStack(spacing: 16) {
                Button {
                    select(profile)
                } label: {
                    rowLabel(profile)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contextMenu { menuItems(profile) }
                if canUpdate(profile) {
                    Button {
                        update(profile)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(updatingID != nil)
                    .accessibilityLabel("Update key")
                }
                Button {
                    renaming = profile
                } label: {
                    Image(systemName: "pencil")
                }
                .accessibilityLabel("Rename")
                Button {
                    confirmDelete(profile)
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(.red)
                }
                .accessibilityLabel("Delete")
            }
            .focusSection()
        }
    #endif

    @ViewBuilder private func menuItems(_ profile: Profile) -> some View {
        if canUpdate(profile) {
            Button {
                update(profile)
            } label: {
                Label("Update key", systemImage: "arrow.clockwise")
            }
            .disabled(updatingID != nil)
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

// VPN4TV: a name field in a sheet: alerts take no text field before iOS 16.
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

    var body: some View {
        FormView {
            Section {
                TextField("Name", text: $name, prompt: Text("Required"))
                    .autocorrectionDisabled(true)
            }
            Section {
                FormButton {
                    saving = true
                    Task {
                        await onSave(trimmed)
                        dismiss()
                    }
                } label: {
                    Label("Save", systemImage: "checkmark")
                }
                .disabled(saving || trimmed.isEmpty)
            }
        }
        .navigationTitle("Rename")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
        }
    }
}
