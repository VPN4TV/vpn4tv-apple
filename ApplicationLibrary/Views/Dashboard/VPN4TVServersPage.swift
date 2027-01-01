#if os(macOS)
    import Library
    import SwiftUI

    /// VPN4TV: the servers as a page of the Mac's sidebar: the list Home opens
    /// in a sheet, in place of upstream's page of all the core's groups with
    /// their tags and types.
    struct VPN4TVServersPage: View {
        @EnvironmentObject private var environments: ExtensionEnvironments
        @StateObject private var groupModel = GroupListViewModel()

        /// The group Home switches servers with (VPN4TVHomeView.serverGroup).
        private var group: OutboundGroup? {
            groupModel.groups.first { $0.type == "selector" && $0.selectable }
                ?? groupModel.groups.first { $0.selectable }
        }

        var body: some View {
            ZStack {
                if let group, !group.items.isEmpty {
                    VPN4TVServerListView(groupModel: groupModel, groupTag: group.tag, isEmbedded: true)
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear {
                environments.connect()
                groupModel.connect()
            }
            .onReceive(environments.commandClient.$groups) { groups in
                Task { @MainActor in
                    groupModel.setGroups(groups)
                }
            }
        }
    }
#endif
