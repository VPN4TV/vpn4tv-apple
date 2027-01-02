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
// On the iPhone and the iPad a key of one's own comes in from the sheet's bar,
// as on Android: Paste (the system's paste button, no question about the
// clipboard) adds a key at once, or opens the paste screen with what was not
// one; Add opens the bot's onboarding. Text or a link dropped on the list is
// added too (VPN4TVKeyImport). On the iPad and the iPhone Duo's inner display,
// where the server list stands beside Home, the same rows stand under the
// key's name instead of a sheet (inline): the same actions, Paste under the
// rows, Rename and the paste screen pushed by Home in its own navigation
// (InlineActions); Home's own button adds a key from the bot and takes drops.
@MainActor
public struct VPN4TVProfilesView: View {
    @EnvironmentObject private var environments: ExtensionEnvironments
    #if os(iOS)
        /// VPN4TV: what the rows under the key's name ask of Home, which
        /// pushes Rename and the paste screen in its own navigation, where
        /// they stay while Home lays itself out again (a rotation, a fold).
        public struct InlineActions {
            let rename: (Profile) -> Void
            let paste: (String) -> Void

            public init(rename: @escaping (Profile) -> Void, paste: @escaping (String) -> Void) {
                self.rename = rename
                self.paste = paste
            }
        }

        /// Under the key's name on Home, not in a sheet.
        private let inlineActions: InlineActions?
    #endif
    @State private var profiles: [Profile] = []
    /// VPN4TV: the keys bought in the App Store, by link (StoreKeys): their
    /// order number for support and the way to the subscription's page.
    @State private var bought: [String: StoreKeys.Bought] = [:]
    @ObservedObject private var billing = StoreBilling.shared
    @Environment(\.openURL) private var openURL
    @State private var selectedID: Int64 = -1
    @State private var updatingID: Int64?
    @State private var renaming: Profile?
    @State private var alert: AlertState?
    #if os(iOS)
        /// VPN4TV: the list was read once: before that, an empty list says
        /// nothing (no empty state that flashes while the sheet opens).
        @State private var loaded = false
        /// VPN4TV: the ways to a key, inside this sheet: the empty list's
        /// buttons and the bar's.
        @State private var addingKey = false
        @State private var pastingKey = false
        /// What the paste screen opens with: what the bar's Paste found that
        /// was not a key.
        @State private var pasteText = ""
        /// A dropped or pasted key is being added.
        @State private var adding = false
        /// VPN4TV: another key chosen, felt (VPN4TVHaptics).
        @State private var haptic = VPN4TVHapticTrigger()
    #endif

    public init() {
        #if os(iOS)
            inlineActions = nil
        #endif
    }

    #if os(iOS)
        /// The rows under the key's name on Home, not the sheet.
        public init(inline actions: InlineActions) {
            inlineActions = actions
        }
    #endif

    public var body: some View {
        #if os(iOS)
            if inlineActions != nil {
                inlineBody
            } else {
                sheetBody
            }
        #else
            sheetBody
        #endif
    }

    private var sheetBody: some View {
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
        #if os(iOS)
            // VPN4TV: Add Key and Paste key from the empty list open inside
            // this sheet (HIG, sheets: one at a time); a key added there
            // comes back here, into the list.
            .pushDestination(isPresented: $addingKey) {
                VPN4TVOnboardingView()
                    .environmentObject(environments)
            }
            .pushDestination(isPresented: $pastingKey) {
                PasteImportView(text: pasteText, onImported: { pastingKey = false })
                    .environmentObject(environments)
            }
            .vpn4tvHaptics(haptic)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if loaded, !profiles.isEmpty {
                        pasteButton
                        Button {
                            addingKey = true
                        } label: {
                            Label("Add Key", systemImage: "plus")
                        }
                        .disabled(adding)
                    }
                }
            }
            .vpn4tvKeyDrop(isBusy: adding) { key, name in
                addKey(key, name: name)
            }
            .vpn4tvAddingKey(adding)
        #endif
    }

    #if os(iOS)
        /// VPN4TV: the rows under the key's name on Home, where the servers
        /// stand beside it (VPN4TVHomeView): the sheet's rows and actions in
        /// a rounded group like a list's section, without a list of their own
        /// (Home scrolls), and Paste under them. Rename and the paste screen
        /// are Home's to push (InlineActions), Back returns to Home.
        private var inlineBody: some View {
            VStack(spacing: 0) {
                ForEach(Array(profiles.enumerated()), id: \.element.mustID) { index, profile in
                    if index > 0 {
                        Divider()
                            .padding(.leading, 44)
                    }
                    inlineRow(profile)
                }
                if loaded, !profiles.isEmpty {
                    Divider()
                    inlineFooter
                }
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .alert($alert)
            .vpn4tvHaptics(haptic)
            .task { await reload() }
            .onReceive(environments.profileUpdate) { _ in Task { await reload() } }
        }

        /// A key: a tap selects it, the actions button and the long press
        /// update, rename or delete it, as in the sheet.
        private func inlineRow(_ profile: Profile) -> some View {
            HStack(spacing: 4) {
                Button {
                    select(profile)
                } label: {
                    rowLabel(profile)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.plain)
                // The tick is for the eye; VoiceOver hears «selected».
                .accessibilityAddTraits(profile.id == selectedID ? .isSelected : [])
                actionsButton(profile)
            }
            .padding(.leading, 16)
            .padding(.trailing, 4)
            .frame(minHeight: 44)
            .contextMenu { menuItems(profile) }
            // VPN4TV: the row's key for Siri with Apple Intelligence (iOS
            // 18.4 and later), as the sheet's.
            .modifier(VPN4TVEntityAnnotation.key(profile.mustID))
        }

        /// Paste (a key of one's own, as the sheet's bar has it) and, while
        /// one is being added, «Добавление ключа…».
        private var inlineFooter: some View {
            HStack(spacing: 12) {
                if #available(iOS 16.0, *) {
                    PasteButton(supportedContentTypes: VPN4TVKeyItems.types) { providers in
                        Task { @MainActor in
                            if let text = await VPN4TVShareInbox.text(from: providers) {
                                pasted(text)
                            }
                        }
                    }
                    .disabled(adding)
                } else {
                    Button {
                        showPasteScreen("")
                    } label: {
                        Label("Paste Key", systemImage: "doc.on.clipboard")
                    }
                    .disabled(adding)
                }
                if adding {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Adding the key…")
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }

        /// VPN4TV: the system's paste button from iOS 16 (no question about
        /// reading the clipboard; its own title, «Вставить»), dimmed by the
        /// system while the clipboard holds no text or link; before iOS 16 the
        /// paste screen, where the field takes a paste.
        @ViewBuilder private var pasteButton: some View {
            if #available(iOS 16.0, *) {
                PasteButton(supportedContentTypes: VPN4TVKeyItems.types) { providers in
                    Task { @MainActor in
                        if let text = await VPN4TVShareInbox.text(from: providers) {
                            pasted(text)
                        }
                    }
                }
                .labelStyle(.iconOnly)
                .disabled(adding)
            } else {
                Button {
                    pasteText = ""
                    pastingKey = true
                } label: {
                    Label("Paste Key", systemImage: "doc.on.clipboard")
                }
                .disabled(adding)
            }
        }

        /// A key from the clipboard (also inside a copied message:
        /// VPN4TVShareInbox.keyText) is added at once; anything else opens
        /// the paste screen with it, which says what is wrong with it.
        private func pasted(_ text: String) {
            let key = VPN4TVShareInbox.keyText(in: text).text
            switch ManualImporter.preview(key) {
            case .servers, .link:
                addKey(key)
            case .empty, .notAKey:
                showPasteScreen(text)
            }
        }

        /// The paste screen with `text`: in this sheet, or Home's to push.
        private func showPasteScreen(_ text: String) {
            if let inlineActions {
                inlineActions.paste(text)
            } else {
                pasteText = text
                pastingKey = true
            }
        }

        /// A dropped or pasted key, added as the paste screen adds one; the
        /// list then shows it, selected.
        private func addKey(_ text: String, name: String? = nil) {
            guard !adding else { return }
            adding = true
            Task {
                do {
                    try await VPN4TVKeyImport.add(text, name: name, environments: environments)
                    haptic.play(.success)
                    VPN4TVAccessibility.announce(String(localized: "Key added!"))
                } catch {
                    haptic.play(.error)
                    alert = AlertState(action: "import profile", error: error)
                }
                adding = false
                await reload()
            }
        }
    #endif

    @ViewBuilder private var content: some View {
        if profiles.isEmpty {
            #if os(iOS)
                // VPN4TV: the next step as buttons, not a pointer to Home
                // (HIG, writing: an empty screen says what to do and gives the
                // button to do it): the bot's code, or a key of one's own.
                if loaded {
                    VPN4TVEmptyState("No Keys Yet", systemImage: "key", description: billing.buysInStore ? "Buy a key or paste one you already have." : "Add a key via the Telegram bot or paste one you already have.") {
                        Button("Add Key") {
                            addingKey = true
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        Button("Paste Key") {
                            pasteText = ""
                            pastingKey = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }
                } else {
                    Color.clear
                }
            #else
                (billing.buysInStore ? Text("No keys yet. Buy or add a key on the home screen.") : Text("No keys yet. Add a key via Telegram on the home screen."))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            #endif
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
                        #if os(iOS)
                        // VPN4TV: the row's key for Siri with Apple
                        // Intelligence (iOS 18.4 and later).
                        .modifier(VPN4TVEntityAnnotation.key(profile.mustID))
                        #endif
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
                                Label("Rename…", systemImage: "pencil")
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
                // VPN4TV: a key bought in the App Store: its order number
                // (support finds the buyer by it, there is no Telegram).
                if let order = bought(profile)?.orderId {
                    Text(String(format: String(localized: "Order number: %@"), order))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    #if os(iOS)
                        .textSelection(.enabled)
                    #endif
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
                Label("Update Key", systemImage: "arrow.clockwise")
            }
        }
        Button {
            startRename(profile)
        } label: {
            Label("Rename…", systemImage: "pencil")
        }
        if bought(profile) != nil {
            Button {
                manageSubscription()
            } label: {
                Label("Manage Subscription", systemImage: "creditcard")
            }
        }
        Button(role: .destructive) {
            confirmDelete(profile)
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    private func bought(_ profile: Profile) -> StoreKeys.Bought? {
        guard let url = profile.remoteURL, !url.isEmpty else { return nil }
        return bought[url]
    }

    /// VPN4TV: the App Store's own page of the subscription (renewal, payment
    /// method, cancelling); the Apple TV, which has none, is told where it is.
    private func manageSubscription() {
        Task {
            if let where_ = await VPN4TVPurchaseSection.manage(openURL: openURL) {
                alert = AlertState(title: String(localized: "Manage Subscription"), message: where_)
            }
        }
    }

    /// Rename: pushed in this sheet, or by Home for the rows under the key's
    /// name (InlineActions).
    private func startRename(_ profile: Profile) {
        #if os(iOS)
            if let inlineActions {
                inlineActions.rename(profile)
                return
            }
        #endif
        renaming = profile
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
        bought = await StoreKeys.allBought()
        profiles = list
        selectedID = list.contains(where: { $0.id == selected }) ? selected : (list.first?.id ?? -1)
        #if os(iOS)
            loaded = true
        #endif
    }

    /// As the Home picker did: the stored selection, then the tunnel.
    private func select(_ profile: Profile) {
        guard let id = profile.id, id != selectedID else { return }
        selectedID = id
        #if os(iOS)
            haptic.play(.selection)
        #endif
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

    /// VPN4TV: what deleting does. A key bought in the App Store goes, its
    /// subscription stays: said before the key is deleted, with the way back.
    private func deleteMessage(_ profile: Profile) -> String {
        if bought(profile) != nil {
            return String(localized: "The key is removed from this device. The subscription stays: cancel it in your Apple account's subscriptions. Restore Purchases brings the key back.")
        }
        if billing.buysInStore {
            return String(localized: "The key is removed from this device. You can add it again.")
        }
        return String(localized: "The key is removed from this device. You can add it again via Telegram.")
    }

    private func confirmDelete(_ profile: Profile) {
        alert = AlertState(
            title: String(format: String(localized: "Delete %@?"), profile.name),
            message: deleteMessage(profile),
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
// Cancel. Home pushes it too, for the keys under the key's name.
struct RenameProfileView: View {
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
        .navigationTitle("Rename Key")
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    saveButton
                        .disabled(!canSave)
                        // VPN4TV: Return saves from a keyboard (HIG, keyboards).
                        .vpn4tvReturnKey()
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
