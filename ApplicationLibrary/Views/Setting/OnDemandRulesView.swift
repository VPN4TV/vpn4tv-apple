import Foundation
import Library
import SwiftUI

private enum OnDemandMode: String, CaseIterable, Identifiable {
    case disabled
    case alwaysOn
    case enabled

    var id: String {
        rawValue
    }

    var name: String {
        switch self {
        case .disabled: String(localized: "Manual Only")
        case .alwaysOn: String(localized: "Always Connected")
        case .enabled: String(localized: "By Rules")
        }
    }

    var description: String {
        switch self {
        case .disabled: String(localized: "The VPN connects only when you press Connect. The system never starts it by itself.")
        case .alwaysOn: String(localized: "The system keeps the VPN connected on every network — including after a reboot or closing the app — and reconnects automatically if the connection drops.")
        case .enabled: String(localized: "The system connects or disconnects the VPN according to the rules below (Wi-Fi network, connection type, and so on). Rules are checked top to bottom — the first match wins.")
        }
    }
}

public struct OnDemandRulesView: View {
    @EnvironmentObject private var environments: ExtensionEnvironments
    @State private var isLoading = true
    @State private var alert: AlertState?
    @State private var mode: OnDemandMode = .disabled
    @State private var rules: [OnDemandRule] = []
    @State private var editingRule: OnDemandRule?
    @State private var isAddingRule = false
    @State private var loadTask: Task<Void, Never>?
    @State private var confirmReset = false
    #if os(iOS)
        @State private var editMode: EditMode = .inactive
    #endif

    public init() {}
    public var body: some View {
        Group {
            if isLoading {
                ProgressView().onAppear {
                    loadTask = Task {
                        await loadSettings()
                    }
                }
            } else {
                FormView {
                    modePicker

                    if mode == .enabled {
                        rulesSection
                    }

                    resetButton
                }
            }
        }
        .navigationTitle("Auto-Connect")
        .onDisappear {
            loadTask?.cancel()
        }
        .alert($alert)
        // VPN4TV: the reset takes the mode and every rule the user made, and
        // in «Manual only» the rules are not even on screen: it asks first
        // (HIG, feedback: warn before data loss that cannot be undone).
        .confirmationDialog("Reset auto-connect?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset Rules", role: .destructive) {
                reset()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The mode goes back to Manual Only, and every rule is deleted.")
        }
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .modifier(EditToolbarItem(isShown: hasRulesToEdit))
            .environment(\.editMode, $editMode)
            .onChangeCompat(of: hasRulesToEdit) { shown in
                // Not left editing a list that went away.
                if !shown {
                    editMode = .inactive
                }
            }
        #endif
        #if !os(tvOS)
        .platformSheet(isPresented: $isAddingRule) {
            OnDemandRuleEditView(rule: OnDemandRule(), isNew: true) { newRule in
                rules.append(newRule)
                Task {
                    await saveRules()
                }
            }
        }
        .platformSheet(item: $editingRule) { rule in
            OnDemandRuleEditView(rule: rule, isNew: false) { updatedRule in
                if let index = rules.firstIndex(where: { $0.id == updatedRule.id }) {
                    rules[index] = updatedRule
                    Task {
                        await saveRules()
                    }
                }
            }
        }
        #endif
    }

    private var modePicker: some View {
        Section {
            Picker("Mode", selection: $mode) {
                ForEach(OnDemandMode.allCases) { m in
                    Text(m.name).tag(m)
                }
            }
            .onChange(of: mode) { newValue in
                Task {
                    await saveMode(newValue)
                }
            }
        } footer: {
            // Explain all three modes at once, not just the selected one.
            VStack(alignment: .leading, spacing: 6) {
                ForEach(OnDemandMode.allCases) { m in
                    Text(.init("**\(m.name)** — \(m.description)"))
                }
            }
        }
    }

    private var rulesSection: some View {
        Section {
            if rules.isEmpty {
                Text("No Rules")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            } else {
                ForEach(rules) { rule in
                    ruleRow(rule)
                }
                .onMove { from, to in
                    rules.move(fromOffsets: from, toOffset: to)
                    Task {
                        await saveRules()
                    }
                }
                .onDelete { offsets in
                    rules.remove(atOffsets: offsets)
                    Task {
                        await saveRules()
                    }
                }
            }
        } header: {
            HStack {
                Text("Rules")
                Spacer()
                #if os(tvOS)
                    FormNavigationLink {
                        OnDemandRuleEditView(rule: OnDemandRule(), isNew: true) { newRule in
                            rules.append(newRule)
                            Task {
                                await saveRules()
                            }
                        }
                    } label: {
                        Image(systemName: "plus.circle.fill")
                    }
                    .accessibilityLabel(Text("New Rule"))
                #else
                    Button {
                        isAddingRule = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                    }
                    // VPN4TV: a name for VoiceOver, the symbol has none.
                    .accessibilityLabel(Text("New Rule"))
                    #if os(macOS)
                    .buttonStyle(.plain)
                    #endif
                #endif
            }
        } footer: {
            Text("Rules are evaluated in order from top to bottom. The first matching rule determines the action.")
        }
    }

    @ViewBuilder
    private func ruleRow(_ rule: OnDemandRule) -> some View {
        #if os(tvOS)
            FormNavigationLink {
                OnDemandRuleEditView(rule: rule, isNew: false) { updatedRule in
                    if let index = rules.firstIndex(where: { $0.id == updatedRule.id }) {
                        rules[index] = updatedRule
                        Task {
                            await saveRules()
                        }
                    }
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(rule.action.name)
                        .fontWeight(.medium)
                    Text(ruleDescription(rule))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        #else
            Button {
                editingRule = rule
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(rule.action.name)
                            .fontWeight(.medium)
                        Text(ruleDescription(rule))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    // VPN4TV: forward, turning with a right-to-left language.
                    Image(systemName: "chevron.forward")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            #if os(macOS)
            .buttonStyle(.plain)
            #elseif os(iOS)
            .foregroundStyle(.primary)
            #endif
        #endif
    }

    /// VPN4TV: in the app's language, the conditions by the names the rule
    /// editor gives them (upstream's were English in every language: the row
    /// shows a String, which Text does not translate). «Правил подключения: 2»
    /// rather than a count before a noun, which Russian declines by number.
    private func ruleDescription(_ rule: OnDemandRule) -> String {
        var parts: [String] = []

        if rule.interfaceType != .any {
            parts.append(rule.interfaceType.name)
        }

        if !rule.ssidMatch.isEmpty {
            let ssids = rule.ssidMatch.prefix(2).joined(separator: ", ")
            if rule.ssidMatch.count > 2 {
                parts.append("SSID: \(ssids) +\(rule.ssidMatch.count - 2)")
            } else {
                parts.append("SSID: \(ssids)")
            }
        }

        if !rule.dnsSearchDomainMatch.isEmpty {
            parts.append(String(localized: "DNS Search Domain"))
        }

        if !rule.dnsServerAddressMatch.isEmpty {
            parts.append(String(localized: "DNS Server Address"))
        }

        if !rule.probeURL.isEmpty {
            parts.append(String(localized: "Probe URL"))
        }

        if rule.action == .evaluateConnection, !rule.connectionRules.isEmpty {
            parts.append(String(localized: "Connection rules: \(rule.connectionRules.count)"))
        }

        if parts.isEmpty {
            return String(localized: "All networks")
        }
        return parts.joined(separator: " · ")
    }

    /// VPN4TV: red by its role, not painted, and asks first (confirmReset);
    /// a verb with what it resets (HIG, writing: buttons are verbs).
    private var resetButton: some View {
        FormButton(role: .destructive) {
            confirmReset = true
        } label: {
            Label("Reset Rules", systemImage: "arrow.counterclockwise")
        }
    }

    /// VPN4TV: «Изменить» only when there are rules on the screen to edit:
    /// the rules show in «По правилам» alone, and it stood greyed out in the
    /// other modes and with no rules (HIG, toolbars: no item that can do
    /// nothing).
    private var hasRulesToEdit: Bool {
        mode == .enabled && !rules.isEmpty
    }

    private func reset() {
        Task {
            do {
                try await SharedPreferences.resetOnDemandRules()
                await updateService()
                isLoading = true
            } catch {
                alert = AlertState(action: "reset on-demand rules", error: error)
            }
        }
    }

    private func saveMode(_ newMode: OnDemandMode) async {
        let alwaysOn = newMode == .alwaysOn
        let onDemandEnabled = newMode == .enabled
        await SharedPreferences.alwaysOn.set(alwaysOn)
        await SharedPreferences.onDemandEnabled.set(onDemandEnabled)
        await updateService()
    }

    private func updateService() async {
        guard let profile = environments.extensionProfile, profile.status.isConnected else {
            return
        }
        do {
            let enabled = mode != .disabled
            try await profile.updateOnDemand(enabled: enabled, useDefaultRules: mode == .alwaysOn)
        } catch {
            alert = AlertState(action: "update on-demand rules", error: error)
        }
    }

    private func saveRules() async {
        await SharedPreferences.onDemandRules.set(rules)
        let savedRules = await SharedPreferences.onDemandRules.get()
        if savedRules != rules {
            // VPN4TV: what happened as the title; no error to tell why.
            alert = AlertState(errorTitle: String(localized: "Couldn't Save the Rules"), message: String(localized: "Try again."))
            return
        }
        await updateService()
    }

    private func loadSettings() async {
        let alwaysOn = await SharedPreferences.alwaysOn.get()
        let onDemandEnabled = await SharedPreferences.onDemandEnabled.get()
        if alwaysOn {
            mode = .alwaysOn
        } else if onDemandEnabled {
            mode = .enabled
        } else {
            mode = .disabled
        }
        rules = await SharedPreferences.onDemandRules.get()
        isLoading = false
    }
}

private struct OnDemandRuleEditView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var rule: OnDemandRule
    private let onSave: (OnDemandRule) -> Void
    private let isNew: Bool

    @State private var editingConnectionRule: EvaluateConnectionRule?
    @State private var isAddingConnectionRule = false

    private var isProbeURLValid: Bool {
        guard !rule.probeURL.isEmpty else { return true }
        guard let url = URL(string: rule.probeURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return false }
        return true
    }

    init(rule: OnDemandRule, isNew: Bool, onSave: @escaping (OnDemandRule) -> Void) {
        _rule = State(initialValue: rule)
        self.onSave = onSave
        self.isNew = isNew
    }

    var body: some View {
        Form {
            actionSection
            conditionsSection
            if rule.action == .evaluateConnection {
                connectionRulesSection
            }
            #if os(tvOS)
                Section {
                    Button(isNew ? "Create" : "Save") {
                        onSave(rule)
                        dismiss()
                    }
                    .disabled(!isProbeURLValid)
                }
            #endif
        }
        .navigationTitle(isNew ? "New Rule" : "Edit Rule")
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
        #if !os(tvOS)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    dismiss()
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(isNew ? "Create" : "Save") {
                    onSave(rule)
                    dismiss()
                }
                .disabled(!isProbeURLValid)
                .vpn4tvReturnKey()
            }
        }
        #endif
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        #if os(iOS)
        // VPN4TV: a connection rule opens inside this sheet's navigation, not
        // as a second sheet over it (HIG, sheets: one sheet at a time; the
        // next step of a sheet has Back on the left, Save on the right).
        .pushDestination(isPresented: $isAddingConnectionRule) {
            EvaluateConnectionRuleEditView(rule: EvaluateConnectionRule(), isPushed: true) { newRule in
                rule.connectionRules.append(newRule)
            }
        }
        .pushDestination(item: $editingConnectionRule) { connRule in
            EvaluateConnectionRuleEditView(rule: connRule, isPushed: true) { updatedRule in
                if let index = rule.connectionRules.firstIndex(where: { $0.id == updatedRule.id }) {
                    rule.connectionRules[index] = updatedRule
                }
            }
        }
        #else
        .platformSheet(isPresented: $isAddingConnectionRule, size: .small) {
            EvaluateConnectionRuleEditView(rule: EvaluateConnectionRule()) { newRule in
                rule.connectionRules.append(newRule)
            }
        }
        .platformSheet(item: $editingConnectionRule, size: .small) { connRule in
            EvaluateConnectionRuleEditView(rule: connRule) { updatedRule in
                if let index = rule.connectionRules.firstIndex(where: { $0.id == updatedRule.id }) {
                    rule.connectionRules[index] = updatedRule
                }
            }
        }
        #endif
    }

    private var actionSection: some View {
        Section {
            Picker("Action", selection: $rule.action) {
                ForEach(OnDemandRuleAction.allCases) { action in
                    Text(action.name).tag(action)
                }
            }
            #if os(iOS)
            .pickerStyle(.menu)
            #endif

            Picker("Interface Type", selection: $rule.interfaceType) {
                ForEach(OnDemandRuleInterfaceType.availableCases, id: \.self) { type in
                    Text(type.name).tag(type)
                }
            }
            #if os(iOS)
            .pickerStyle(.menu)
            #endif
        } header: {
            Text("Action")
        } footer: {
            Text(rule.action.actionDescription)
        }
    }

    private var conditionsSection: some View {
        Section {
            StringListSection(title: "SSID Match", placeholder: "Add SSID", items: $rule.ssidMatch)
            StringListSection(title: "DNS Search Domain", placeholder: "Add domain", items: $rule.dnsSearchDomainMatch)
            StringListSection(title: "DNS Server Address", placeholder: "Add DNS server IP", items: $rule.dnsServerAddressMatch)
            probeURLSection
        } header: {
            Text("Conditions")
        } footer: {
            Text("All specified conditions must match for the rule to apply. Leave empty to match any network.")
        }
    }

    @ViewBuilder
    private var probeURLSection: some View {
        #if !os(tvOS)
            VStack(alignment: .leading) {
                HStack {
                    Text("Probe URL")
                    Spacer()
                    TextField("http://...", text: $rule.probeURL)
                        .multilineTextAlignment(.trailing)
                    #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                    #endif
                }
                if !isProbeURLValid {
                    // VPN4TV: the app's red, readable as small text in the
                    // light appearance (VPN4TVBrand).
                    Text("Only HTTP and HTTPS URLs are allowed")
                        .font(.caption)
                        .foregroundStyle(Color.vpn4tvFailure)
                }
            }
        #else
            HStack {
                Text("Probe URL")
                Spacer()
                Text(rule.probeURL.isEmpty ? "Not set" : rule.probeURL)
                    .foregroundStyle(.secondary)
            }
        #endif
    }

    private var connectionRulesSection: some View {
        Section {
            if rule.connectionRules.isEmpty {
                Text("No connection rules. Add rules to specify which domains trigger VPN connection.")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            } else {
                ForEach(rule.connectionRules) { connRule in
                    Button {
                        editingConnectionRule = connRule
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(connRule.action.name)
                                    .fontWeight(.medium)
                                if !connRule.matchDomains.isEmpty {
                                    Text(connRule.matchDomains.prefix(3).joined(separator: ", "))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            #if !os(tvOS)
                                // VPN4TV: forward, turning with a right-to-left language.
                                Image(systemName: "chevron.forward")
                                    .foregroundStyle(.secondary)
                                    .font(.caption)
                                    .accessibilityHidden(true)
                            #endif
                        }
                        .contentShape(Rectangle())
                    }
                    #if os(macOS)
                    .buttonStyle(.plain)
                    #elseif os(iOS)
                    .foregroundStyle(.primary)
                    #endif
                }
                .onMove { from, to in
                    rule.connectionRules.move(fromOffsets: from, toOffset: to)
                }
                .onDelete { offsets in
                    rule.connectionRules.remove(atOffsets: offsets)
                }
            }
        } header: {
            HStack {
                Text("Connection Rules")
                Spacer()
                Button {
                    isAddingConnectionRule = true
                } label: {
                    Image(systemName: "plus.circle.fill")
                }
                // VPN4TV: a name for VoiceOver, the symbol has none.
                .accessibilityLabel(Text("Add"))
                #if os(macOS)
                .buttonStyle(.plain)
                #endif
            }
        } footer: {
            Text("When action is 'Evaluate Connection', these rules determine whether to connect based on the destination host.")
        }
    }
}

private struct EvaluateConnectionRuleEditView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var rule: EvaluateConnectionRule
    private let onSave: (EvaluateConnectionRule) -> Void
    /// Pushed inside the rule's sheet (iOS): Back leaves it, no Cancel.
    private let isPushed: Bool

    @State private var domainText = ""
    @State private var dnsServerText = ""
    @State private var dnsServerError: String?

    private func isValidIPAddress(_ string: String) -> Bool {
        var sin = sockaddr_in()
        var sin6 = sockaddr_in6()
        return string.withCString { cstring in
            inet_pton(AF_INET, cstring, &sin.sin_addr) == 1 ||
                inet_pton(AF_INET6, cstring, &sin6.sin6_addr) == 1
        }
    }

    private var isProbeURLValid: Bool {
        guard !rule.probeURL.isEmpty else { return true }
        guard let url = URL(string: rule.probeURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return false }
        return true
    }

    private var canSave: Bool {
        !rule.matchDomains.isEmpty && isProbeURLValid
    }

    init(rule: EvaluateConnectionRule, isPushed: Bool = false, onSave: @escaping (EvaluateConnectionRule) -> Void) {
        _rule = State(initialValue: rule)
        self.isPushed = isPushed
        self.onSave = onSave
    }

    var body: some View {
        Form {
            Section {
                Picker("Action", selection: $rule.action) {
                    ForEach(EvaluateConnectionRuleAction.allCases) { action in
                        Text(action.name).tag(action)
                    }
                }
                #if os(iOS)
                .pickerStyle(.menu)
                #endif
            } header: {
                Text("Action")
            } footer: {
                if rule.action == .connectIfNeeded {
                    Text("Connect VPN if the destination is not directly accessible.")
                } else {
                    Text("Never connect VPN for matching domains.")
                }
            }

            Section {
                matchDomainsSection
            } header: {
                Text("Match Domains")
            } footer: {
                Text("Domains that trigger this rule. The rule matches if the destination host shares a suffix with any domain in this list.")
            }

            if rule.action == .connectIfNeeded {
                Section {
                    useDNSServersSection
                } header: {
                    Text("DNS Servers")
                } footer: {
                    Text("DNS servers to use for resolving the destination. If resolution fails, VPN is started.")
                }

                #if !os(tvOS)
                    Section {
                        HStack {
                            Text("Probe URL")
                            Spacer()
                            TextField("http://...", text: $rule.probeURL)
                                .multilineTextAlignment(.trailing)
                            #if os(iOS)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                            #endif
                        }
                    } header: {
                        Text("Probe URL")
                    } footer: {
                        Text("If set, a request is sent to this URL. If it doesn't return HTTP 200, VPN is started.")
                    }
                #endif
            }
        }
        .navigationTitle("Connection Rule")
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
            .modifier(CancelToolbarItem(isShown: !isPushed) { dismiss() })
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(rule)
                        dismiss()
                    }
                    .disabled(!canSave)
                    .vpn4tvReturnKey()
                }
            }
        #if os(macOS)
            .formStyle(.grouped)
        #endif
    }

    @ViewBuilder
    private var matchDomainsSection: some View {
        #if !os(tvOS)
            ForEach(rule.matchDomains, id: \.self) { domain in
                HStack {
                    Text(domain)
                    Spacer()
                    Button {
                        rule.matchDomains.removeAll { $0 == domain }
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .foregroundStyle(.red)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    // VPN4TV: a name for VoiceOver, 44 pt to tap (HIG, buttons).
                    .accessibilityLabel(Text("Delete"))
                }
            }
            HStack {
                TextField("Add domain (e.g., example.com)", text: $domainText)
                    .onSubmit {
                        addDomain()
                    }
                Button {
                    addDomain()
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(domainText.isEmpty)
                .accessibilityLabel(Text("Add"))
            }
        #else
            ForEach(rule.matchDomains, id: \.self) { domain in
                Text(domain)
            }
            .onDelete { offsets in
                rule.matchDomains.remove(atOffsets: offsets)
            }
        #endif
    }

    @ViewBuilder
    private var useDNSServersSection: some View {
        #if !os(tvOS)
            ForEach(rule.useDNSServers, id: \.self) { server in
                HStack {
                    Text(server)
                    Spacer()
                    Button {
                        rule.useDNSServers.removeAll { $0 == server }
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .foregroundStyle(.red)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    // VPN4TV: a name for VoiceOver, 44 pt to tap (HIG, buttons).
                    .accessibilityLabel(Text("Delete"))
                }
            }
            VStack(alignment: .leading) {
                HStack {
                    TextField("Add DNS server IP", text: $dnsServerText)
                        .onSubmit {
                            addDNSServer()
                        }
                    Button {
                        addDNSServer()
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(dnsServerText.isEmpty)
                    .accessibilityLabel(Text("Add"))
                }
                if let error = dnsServerError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(Color.vpn4tvFailure)
                }
            }
        #else
            ForEach(rule.useDNSServers, id: \.self) { server in
                Text(server)
            }
            .onDelete { offsets in
                rule.useDNSServers.remove(atOffsets: offsets)
            }
        #endif
    }

    private func addDomain() {
        let trimmed = domainText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, !rule.matchDomains.contains(trimmed) {
            rule.matchDomains.append(trimmed)
        }
        domainText = ""
    }

    private func addDNSServer() {
        let trimmed = dnsServerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            dnsServerText = ""
            return
        }
        guard isValidIPAddress(trimmed) else {
            dnsServerError = "Invalid IP address"
            return
        }
        dnsServerError = nil
        if !rule.useDNSServers.contains(trimmed) {
            rule.useDNSServers.append(trimmed)
        }
        dnsServerText = ""
    }
}

private struct StringListSection: View {
    let title: String
    let placeholder: String
    @Binding var items: [String]
    @State private var inputText = ""

    var body: some View {
        #if !os(tvOS)
            DisclosureGroup {
                ForEach(items, id: \.self) { item in
                    HStack {
                        Text(item)
                        Spacer()
                        Button {
                            items.removeAll { $0 == item }
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(.red)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        // VPN4TV: a name for VoiceOver, 44 pt to tap (HIG, buttons).
                        .accessibilityLabel(Text("Delete"))
                    }
                }
                HStack {
                    TextField(placeholder, text: $inputText)
                        .onSubmit {
                            addItem()
                        }
                    Button {
                        addItem()
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(inputText.isEmpty)
                    .accessibilityLabel(Text("Add"))
                }
            } label: {
                HStack {
                    Text(title)
                    Spacer()
                    if !items.isEmpty {
                        Text(verbatim: "\(items.count)")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        #else
            NavigationLink {
                StringListEditView(title: title, placeholder: placeholder, items: $items)
            } label: {
                HStack {
                    Text(title)
                    Spacer()
                    if !items.isEmpty {
                        Text(verbatim: "\(items.count)")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        #endif
    }

    private func addItem() {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, !items.contains(trimmed) {
            items.append(trimmed)
        }
        inputText = ""
    }
}

#if os(tvOS)
    private struct StringListEditView: View {
        let title: String
        let placeholder: String
        @Binding var items: [String]
        @State private var inputText = ""

        var body: some View {
            List {
                Section {
                    ForEach(items, id: \.self) { item in
                        Text(item)
                    }
                    .onDelete { offsets in
                        items.remove(atOffsets: offsets)
                    }
                }
                Section {
                    HStack {
                        TextField(placeholder, text: $inputText)
                        Button("Add") {
                            addItem()
                        }
                        .disabled(inputText.isEmpty)
                    }
                }
            }
            .navigationTitle(title)
        }

        private func addItem() {
            let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !items.contains(trimmed) {
                items.append(trimmed)
            }
            inputText = ""
        }
    }
#endif

/// VPN4TV: Cancel at the leading edge of a sheet's first screen only: a screen
/// pushed inside the sheet has Back there (HIG, sheets: not Cancel, Done and
/// Back together); without an item at all, not an empty one that could take
/// Back's place.
private struct CancelToolbarItem: ViewModifier {
    let isShown: Bool
    let cancel: () -> Void

    func body(content: Content) -> some View {
        if isShown {
            content.toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: cancel)
                }
            }
        } else {
            content
        }
    }
}

#if os(iOS)
    /// VPN4TV: the auto-connect page's «Изменить», there only while it has
    /// something to edit. From iOS 16 the item itself comes and goes (no empty
    /// glass button left in the bar); on iOS 15, whose toolbars cannot hold a
    /// condition, its content does, which leaves nothing on screen there.
    private struct EditToolbarItem: ViewModifier {
        let isShown: Bool

        func body(content: Content) -> some View {
            if #available(iOS 16.0, *) {
                content.toolbar {
                    if isShown {
                        ToolbarItem(placement: .navigationBarTrailing) {
                            EditButton()
                        }
                    }
                }
            } else {
                content.toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        if isShown {
                            EditButton()
                        }
                    }
                }
            }
        }
    }
#endif
