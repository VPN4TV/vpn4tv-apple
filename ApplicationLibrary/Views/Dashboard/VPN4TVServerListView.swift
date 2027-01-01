import Library
import SwiftUI

// VPN4TV: the server list of Home, as Android's ServersScreen. Every server of the
// group Home switches with, with its delay. A tap selects it and the list stays
// open; the toolbar button tests them all again. The list is keyed by server name,
// so the group updates that keep coming refresh rows in place and keep the scroll.
// On the iPhone, the iPad and the Mac (HIG, searching, lists, scroll views,
// settings, progress indicators): a search field («Страна или сервер»), sections by the
// country of the names' prefix with its flag and name, the order by name or by
// latency chosen in the bar, the selected server scrolled to when the list
// opens, and pull to refresh tests the latency again. The names stay whole,
// their « · <id>» tail included. The TV keeps the plain list. On the Mac it is
// a page of the sidebar as well (VPN4TVServersPage).
// On the iPad and the iPhone Duo's inner display the list also stands beside
// Home (embedded: Home's bar holds its title, its buttons and its search), and
// the menu bar's Test latency starts the test (latencyTestRequested).
@MainActor
struct VPN4TVServerListView: View {
    @ObservedObject var groupModel: GroupListViewModel
    let groupTag: String
    /// Beside Home, not in a sheet of its own: no title of its own.
    private let isEmbedded: Bool
    /// A latency test asked for from outside (the menu bar): the list starts
    /// it, once, and sets this back.
    @Binding private var latencyTestRequested: Bool

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(groupModel: GroupListViewModel, groupTag: String, isEmbedded: Bool = false, latencyTestRequested: Binding<Bool> = .constant(false)) {
        self.groupModel = groupModel
        self.groupTag = groupTag
        self.isEmbedded = isEmbedded
        _latencyTestRequested = latencyTestRequested
    }

    /// The latency test in progress, nil when none runs.
    @State private var test: LatencyTest?
    /// A test ran in this list: a server without a delay did not answer it.
    @State private var tested = false
    #if os(iOS)
        /// VPN4TV: another server chosen, felt (VPN4TVHaptics).
        @State private var haptic = VPN4TVHapticTrigger()
    #endif
    #if !os(tvOS)
        /// What the search field holds.
        @State private var query = ""
        /// The order chosen in the bar, kept for the next time.
        @AppStorage("vpn4tv.servers.sort") private var sortName = VPN4TVServerSort.name.rawValue
        /// The servers' order, set when the list opens, when the order is
        /// chosen, when a test ends and when the key's servers change, not with
        /// every delay that comes during a test: the rows do not jump under the
        /// finger.
        @State private var order: [String] = []
        /// The list was scrolled to the selected server once, as it opened.
        @State private var scrolledToSelection = false
    #endif

    private var group: OutboundGroup? {
        groupModel.groups.first { $0.tag == groupTag }
    }

    var body: some View {
        list
            .modifier(ServerListTitle(isShown: !isEmbedded))
            .alert($groupModel.alert)
        #if os(iOS)
            .vpn4tvHaptics(haptic)
        #endif
            .onChangeCompat(of: group) { _ in
                checkTest()
                #if !os(tvOS)
                    keepOrder()
                #endif
            }
            .onAppear(perform: takeTestRequest)
            .onChangeCompat(of: latencyTestRequested) { _ in
                takeTestRequest()
            }
            // Servers that never answered tell nothing: the test ends for them
            // once no news came for as long as the core waits for one server.
            .task(id: test?.id) {
                while test != nil, !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: NSEC_PER_SEC)
                    checkTest()
                }
            }
        #if !os(tvOS)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    sortMenu
                }
                ToolbarItem(placement: .primaryAction) {
                    // VPN4TV: what it does, as its title (VoiceOver, the iPhone
                    // Duo's vertical bar and its overflow read it), and a stopwatch
                    // rather than a zigzag (HIG, toolbars: the meaning of each
                    // control clear).
                    Button {
                        startTest()
                    } label: {
                        if test != nil {
                            ProgressView()
                        } else {
                            Label("Test Latency", systemImage: "stopwatch")
                        }
                    }
                    .disabled(test != nil || group == nil)
                    .accessibilityLabel(Text("Test Latency"))
                }
            }
        #endif
    }

    #if !os(tvOS)
        /// The search field (at the bottom where iOS 26 puts it, else under
        /// the title; in the Mac's toolbar), the sections, pull to refresh, and
        /// the scroll to the selected server.
        private var list: some View {
            let sections = currentSections
            return ScrollViewReader { proxy in
                List {
                    if let group {
                        let items = Dictionary(group.items.map { ($0.tag, $0) }, uniquingKeysWith: { first, _ in first })
                        ForEach(sections) { section in
                            if section.kind == .auto || section.kind == .other(titled: false) {
                                Section {
                                    rows(section, items: items, group: group)
                                }
                            } else {
                                Section {
                                    rows(section, items: items, group: group)
                                } header: {
                                    sectionHeader(section)
                                }
                            }
                        }
                    }
                }
                .searchable(text: $query, prompt: Text("Country or Server"))
                .refreshable {
                    await refreshLatency()
                }
                .overlay {
                    if group != nil, sections.isEmpty, !query.trimmingCharacters(in: .whitespaces).isEmpty {
                        nothingFound
                    }
                }
                .onAppear {
                    keepOrder()
                    scrollToSelection(proxy)
                }
                .onChangeCompat(of: group) { _ in
                    scrollToSelection(proxy)
                }
                .onChangeCompat(of: sortName) { _ in
                    order = sortedTags()
                }
            }
        }

        @ViewBuilder
        private func rows(_ section: VPN4TVServerSection, items: [String: OutboundGroupItem], group: OutboundGroup) -> some View {
            ForEach(section.tags, id: \.self) { tag in
                if let item = items[tag] {
                    row(item, in: group)
                        .id(tag)
                }
            }
        }

        /// The country's flag for the eye, its name for everyone; «Другие»
        /// for the servers without one.
        @ViewBuilder
        private func sectionHeader(_ section: VPN4TVServerSection) -> some View {
            switch section.kind {
            case let .country(code):
                HStack(spacing: 6) {
                    Text(verbatim: VPN4TVServers.flag(ofCode: code))
                        .accessibilityHidden(true)
                    Text(verbatim: VPN4TVServers.countryName(ofCode: code) ?? code)
                }
            case .other:
                Text("Other")
            case .auto:
                EmptyView()
            }
        }

        /// Nothing the search found: the system's own screen for it on iOS 17
        /// and later.
        @ViewBuilder
        private var nothingFound: some View {
            if #available(iOS 17.0, macOS 14.0, *) {
                ContentUnavailableView.search(text: query.trimmingCharacters(in: .whitespaces))
            } else {
                Text("Nothing Found")
                    .foregroundStyle(.secondary)
            }
        }

        private var sortMenu: some View {
            Menu {
                Picker("Sort By", selection: $sortName) {
                    Text("By Name").tag(VPN4TVServerSort.name.rawValue)
                    Text("By Latency").tag(VPN4TVServerSort.latency.rawValue)
                }
            } label: {
                Label("Sort By", systemImage: "arrow.up.arrow.down")
            }
            .accessibilityLabel(Text("Sort By"))
        }

        private var sort: VPN4TVServerSort {
            VPN4TVServerSort(rawValue: sortName) ?? .name
        }

        /// The servers in the order they stand (a server new to the key at the
        /// end until the order is set again), found by the search, in
        /// sections.
        private var currentSections: [VPN4TVServerSection] {
            guard let group else { return [] }
            let tags = group.items.map(\.tag)
            let ordered: [String]
            if order.isEmpty {
                ordered = sortedTags()
            } else {
                let present = Set(tags)
                let placed = Set(order)
                ordered = order.filter(present.contains) + tags.filter { !placed.contains($0) }
            }
            return VPN4TVServerSections.sections(ordered, query: query)
        }

        private func sortedTags() -> [String] {
            guard let group else { return [] }
            let delays = Dictionary(group.items.map { ($0.tag, $0.urlTestDelay) }, uniquingKeysWith: { first, _ in first })
            return VPN4TVServerSections.order(group.items.map(\.tag), delays: delays, sort: sort)
        }

        /// The order set again when there is none yet or the key's servers
        /// changed; not for new delays.
        private func keepOrder() {
            guard let group else { return }
            if order.isEmpty || Set(order) != Set(group.items.map(\.tag)) {
                order = sortedTags()
            }
        }

        /// Once, when the list first has its servers: the selected one in the
        /// middle (HIG, scroll views: scroll to help people find their
        /// place); «Авто (лучший)» is at the top already.
        private func scrollToSelection(_ proxy: ScrollViewProxy) {
            guard !scrolledToSelection, let group, !group.items.isEmpty else { return }
            scrolledToSelection = true
            let selected = group.selected
            guard selected != VPN4TVServers.autoTag, group.items.contains(where: { $0.tag == selected }) else { return }
            Task { @MainActor in
                // Once the rows are laid out in the opening sheet.
                try? await Task.sleep(nanoseconds: 150 * NSEC_PER_MSEC)
                proxy.scrollTo(selected, anchor: .center)
            }
        }

        /// Pull to refresh: the test starts; the pull's spinner waits for the
        /// first seconds of it, the rows keep theirs to the end.
        private func refreshLatency() async {
            startTest()
            for _ in 0 ..< 40 {
                guard test != nil else { return }
                try? await Task.sleep(nanoseconds: 100 * NSEC_PER_MSEC)
            }
        }
    #else
        private var list: some View {
            List {
                // VPN4TV: on tvOS the test is the list's first row: at the top right
                // it sat under the system's "Connected" badge for the first seconds,
                // and tvOS wants the screen's controls in its content (HIG, modality).
                #if os(tvOS)
                    Button {
                        startTest()
                    } label: {
                        HStack(spacing: 12) {
                            Label("Test Latency", systemImage: "stopwatch")
                            if test != nil {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    // Enabled during the test, which a second press does not start
                    // again (startTest): a disabled row gives up the focus, which
                    // went to «Авто (лучший)» or the first server, where the next
                    // press of Select switched the running tunnel's server. The
                    // spinner in the row says the test runs.
                    .disabled(group == nil)
                #endif
                if let group {
                    ForEach(group.items, id: \.tag) { item in
                        row(item, in: group)
                    }
                }
            }
        }
    #endif

    /// A server: a tap selects it, the list stays open.
    private func row(_ item: OutboundGroupItem, in group: OutboundGroup) -> some View {
        let selected = item.tag == group.selected
        return Button {
            #if os(iOS)
                if !selected {
                    haptic.play(.selection)
                }
            #endif
            groupModel.selectOutbound(groupTag: group.tag, outboundTag: item.tag) {
                // VPN4TV: a change of server the person made,
                // told to the system as «Подключить VPN4TV к …»
                // (iOS 17 and later).
                #if os(iOS)
                    if #available(iOS 17.0, *), !selected {
                        VPN4TVIntentDonations.serverChosen(item.tag)
                    }
                #endif
            }
        } label: {
            // VPN4TV: as the key list: the tick in front, the name
            // in the text colour (HIG, color: one meaning per colour).
            HStack(spacing: 12) {
                SelectionCheckmark(isSelected: selected)
                // At the accessibility text sizes the delay goes
                // under the name (HIG, typography › Dynamic Type).
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        name(item)
                        delay(item)
                    }
                    Spacer(minLength: 0)
                } else {
                    name(item)
                    Spacer()
                    delay(item)
                }
            }
            .contentShape(Rectangle())
        }
        #if os(macOS)
        // A row of a list, not a grey button in each.
        .buttonStyle(.plain)
        #endif
        // The tick is for the eye; VoiceOver hears «selected».
        .accessibilityAddTraits(selected ? .isSelected : [])
        #if os(iOS)
            .modifier(VPN4TVEntityAnnotation.server(item.tag))
        #endif
    }

    /// VPN4TV: the name from its start, where the servers differ (the
    /// « · 960663» after it is the account's, the same on every server), over
    /// two lines when it must, cut at its end only past them. In the text
    /// colour, not the button's blue (4.3:1 on a dark row, 3.5:1 on a light
    /// one): `Color.primary`, as the hierarchical `.primary` takes the
    /// button's tint. The TV keeps the hierarchical style: its focused row is
    /// light and turns the text dark.
    private func name(_ item: OutboundGroupItem) -> some View {
        // The urltest group by what it does, not its tag.
        Text(verbatim: item.tag == "auto" ? String(localized: "Auto (Best)") : item.tag)
        #if os(tvOS)
            .foregroundStyle(.primary)
        #else
            .foregroundStyle(Color.primary)
        #endif
            .lineLimit(2)
            .truncationMode(.tail)
    }

    /// VPN4TV: the delay a server answered with; during a test a spinner until it
    /// has answered or failed; «нет ответа» when a test got nothing from it; a
    /// dash for no delay known yet (HIG, loading and feedback: show that it is
    /// still loading, and that it failed).
    @ViewBuilder
    private func delay(_ item: OutboundGroupItem) -> some View {
        if let test, !test.isSettled(item) {
            ProgressView()
        } else if item.urlTestDelay > 0 {
            Text(item.delayString)
                .foregroundStyle(item.delayColor)
                .monospacedDigit()
        } else if tested {
            Text("No Answer")
                .foregroundStyle(Self.secondaryText)
        } else {
            Text(verbatim: "—")
                .foregroundStyle(Self.secondaryText)
                .accessibilityLabel(Text("No data"))
        }
    }

    /// The secondary text colour, not the button's tint at a lower level; on
    /// the TV the hierarchical one, for the focused row (see `name`).
    private static var secondaryText: some ShapeStyle {
        #if os(tvOS)
            HierarchicalShapeStyle.secondary
        #else
            Color.secondary
        #endif
    }

    /// The test the menu bar asked for, once the list is there to run it.
    private func takeTestRequest() {
        guard latencyTestRequested else { return }
        latencyTestRequested = false
        startTest()
    }

    // The core starts the test and returns at once; the delays then come with
    // the group updates. The spinner stays until every server has answered or
    // failed (LatencyTest), not for a fixed two seconds.
    private func startTest() {
        guard !groupTag.isEmpty, test == nil, let group else { return }
        test = LatencyTest(items: group.items)
        groupModel.performURLTest(groupTag)
    }

    private func checkTest() {
        guard var current = test else { return }
        guard let group else {
            finishTest()
            return
        }
        if current.update(with: group.items) {
            finishTest()
        } else {
            test = current
        }
    }

    private func finishTest() {
        test = nil
        tested = true
        #if !os(tvOS)
            // The new delays order the list by latency now.
            order = sortedTags()
        #endif
        // VPN4TV: the spinners just stop; VoiceOver says so.
        VPN4TVAccessibility.announce(String(localized: "Latency test finished"))
    }
}

/// VPN4TV: one run of the latency test. A server has answered when its result
/// is newer than the start (the core keeps whole seconds); it has failed when
/// the result it had is gone (the core deletes it on a failure). A server that
/// had no result and fails changes nothing that can be seen, so the run also
/// ends when nothing new came for longer than the core waits for a server (a
/// 5 s dial and a 15 s request), at most after two minutes.
private struct LatencyTest {
    let id = UUID()
    private let start: Date
    private let resultTimes: [String: Date]
    private var settled: Set<String> = []
    private var lastNews = Date()

    private static let serverTimeout: TimeInterval = 21
    private static let longest: TimeInterval = 120

    init(items: [OutboundGroupItem]) {
        start = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        resultTimes = Dictionary(items.map { ($0.tag, $0.urlTestTime) }, uniquingKeysWith: { first, _ in first })
    }

    /// The groups in the list (the auto pick) are not tested themselves: their
    /// delay is that of the server they use.
    private static func isGroup(_ item: OutboundGroupItem) -> Bool {
        ["selector", "urltest"].contains(item.type.lowercased())
    }

    func isSettled(_ item: OutboundGroupItem) -> Bool {
        if item.urlTestTime >= start {
            return true
        }
        let hadResult = (resultTimes[item.tag]?.timeIntervalSince1970 ?? 0) > 0
        return hadResult && item.urlTestTime.timeIntervalSince1970 <= 0
    }

    /// Takes the servers' state from a group update or the clock; true when
    /// the run is over.
    mutating func update(with items: [OutboundGroupItem]) -> Bool {
        let servers = items.filter { !Self.isGroup($0) }
        let now = Date()
        let newlySettled = servers.filter { !settled.contains($0.tag) && isSettled($0) }
        if !newlySettled.isEmpty {
            settled.formUnion(newlySettled.map(\.tag))
            lastNews = now
        }
        if servers.allSatisfy({ settled.contains($0.tag) }) {
            return true
        }
        return now.timeIntervalSince(lastNews) >= Self.serverTimeout || now.timeIntervalSince(start) >= Self.longest
    }
}

/// VPN4TV: «Серверы» as the title of the list's own sheet; beside Home the
/// bar keeps Home's title.
private struct ServerListTitle: ViewModifier {
    let isShown: Bool

    func body(content: Content) -> some View {
        if isShown {
            content.navigationTitle("Servers")
        } else {
            content
        }
    }
}

/// VPN4TV: the tick of the selected row of the server and key lists, alike in
/// both: in front of the name, in the tint (the green tick of the keys meant
/// «connected» and «fast» elsewhere); the other rows keep its room. Hidden from
/// VoiceOver: the row itself says «selected».
struct SelectionCheckmark: View {
    let isSelected: Bool

    var body: some View {
        Image(systemName: "checkmark")
            .foregroundStyle(.tint)
            .opacity(isSelected ? 1 : 0)
            .accessibilityHidden(true)
    }
}
