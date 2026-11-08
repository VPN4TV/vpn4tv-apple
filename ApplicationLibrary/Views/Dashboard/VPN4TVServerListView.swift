import Library
import SwiftUI

// VPN4TV: the server list of Home, as Android's ServersScreen. Every server of the
// group Home switches with, with its delay. A tap selects it and the list stays
// open; the toolbar button tests them all again. The list is keyed by server name,
// so the group updates that keep coming refresh rows in place and keep the scroll.
@MainActor
struct VPN4TVServerListView: View {
    @ObservedObject var groupModel: GroupListViewModel
    let groupTag: String

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// The latency test in progress, nil when none runs.
    @State private var test: LatencyTest?
    /// A test ran in this list: a server without a delay did not answer it.
    @State private var tested = false

    private var group: OutboundGroup? {
        groupModel.groups.first { $0.tag == groupTag }
    }

    var body: some View {
        List {
            // VPN4TV: on tvOS the test is the list's first row: at the top right
            // it sat under the system's "Connected" badge for the first seconds,
            // and tvOS wants the screen's controls in its content (HIG, modality).
            #if os(tvOS)
                Button {
                    startTest()
                } label: {
                    HStack(spacing: 12) {
                        Label("Test latency", systemImage: "stopwatch")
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
                    let selected = item.tag == group.selected
                    Button {
                        groupModel.selectOutbound(groupTag: group.tag, outboundTag: item.tag)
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
                    // The tick is for the eye; VoiceOver hears «selected».
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        .navigationTitle("Servers")
        .alert($groupModel.alert)
        .onChangeCompat(of: group) { _ in
            checkTest()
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
                        Label("Test latency", systemImage: "stopwatch")
                    }
                }
                .disabled(test != nil || group == nil)
                .accessibilityLabel(Text("Test latency"))
            }
        }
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
        Text(verbatim: item.tag == "auto" ? String(localized: "Auto (best)") : item.tag)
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
            Text("No answer")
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
