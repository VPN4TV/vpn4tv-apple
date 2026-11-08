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

    @State private var isTesting = false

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
                    test()
                } label: {
                    HStack(spacing: 12) {
                        Label("Test latency", systemImage: "bolt.horizontal")
                        if isTesting {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(isTesting || group == nil)
            #endif
            if let group {
                ForEach(group.items, id: \.tag) { item in
                    Button {
                        groupModel.selectOutbound(groupTag: group.tag, outboundTag: item.tag)
                    } label: {
                        HStack(spacing: 12) {
                            // VPN4TV: the urltest group by what it does, not its tag.
                            Text(verbatim: item.tag == "auto" ? String(localized: "Auto (best)") : item.tag)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            if item.urlTestDelay > 0 {
                                Text(item.delayString)
                                    .foregroundStyle(item.delayColor)
                                    .monospacedDigit()
                            }
                            Image(systemName: "checkmark")
                                .foregroundStyle(.tint)
                                .opacity(item.tag == group.selected ? 1 : 0)
                        }
                        .contentShape(Rectangle())
                    }
                }
            }
        }
        .navigationTitle("Servers")
        .alert($groupModel.alert)
        #if !os(tvOS)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    test()
                } label: {
                    if isTesting {
                        ProgressView()
                    } else {
                        Label("Latency", systemImage: "bolt.horizontal")
                    }
                }
                .disabled(isTesting || group == nil)
            }
        }
        #endif
    }

    // The core starts the test and returns at once; the delays then come with the
    // group updates. The spinner only covers the first of them, as on Android.
    private func test() {
        guard !groupTag.isEmpty else { return }
        isTesting = true
        groupModel.performURLTest(groupTag)
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            isTesting = false
        }
    }
}
