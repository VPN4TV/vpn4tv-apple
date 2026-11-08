import ApplicationLibrary
import Foundation
import Libbox
import Library
import SwiftUI

struct MainView: View {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var environments: ExtensionEnvironments
    @State private var selection: NavigationPage = {
        if Variant.screenshotMode,
           let pageValue = ProcessInfo.processInfo.environment["SCREENSHOT_PAGE"],
           let page = NavigationPage(snapshotValue: pageValue)
        {
            return page
        }
        return .dashboard
    }()

    @State private var importProfile: LibboxProfileContent?
    @State private var importRemoteProfile: LibboxImportRemoteProfile?
    /// VPN4TV: the data notice was accepted (App Review 5.4): until then it is
    /// the whole screen, before the VPN permission and before any tab, with
    /// Continue in focus. Read once: a test's launch argument may keep the
    /// stored flag NO.
    @State private var dataNoticeAccepted = VPN4TVDataNoticeView.shown

    var body: some View {
        content
            // VPN4TV: a card of the Top Shelf (TopShelfExtension): Home
            // connects to its server, or switches to it (VPN4TVHomeView). Not
            // before the data notice is accepted. The TV opens no other link:
            // a key never comes by one.
            .onOpenURL { url in
                guard dataNoticeAccepted, let server = VPN4TVConnectLink.server(in: url) else { return }
                selection = .dashboard
                VPN4TVHomeRouter.shared.open(.connectServer(server))
            }
    }

    @ViewBuilder
    private var content: some View {
        if dataNoticeAccepted {
            tabs
        } else {
            VPN4TVDataNoticeView.firstUse {
                dataNoticeAccepted = true
            }
            // As the tabs' rows (the policy's button), where it showed before.
            .labelStyle(VPN4TVRowLabelStyle())
        }
    }

    private var tabs: some View {
        TabView(selection: $selection) {
            ForEach(NavigationPage.allCases, id: \.self) { page in
                NavigationStackCompat {
                    page.contentView
                        .focusSection()
                }
                // VPN4TV: on the stack, so the pushed screens get it too.
                .labelStyle(VPN4TVRowLabelStyle())
                .tag(page)
                .tabItem {
                    page.label
                }
            }
        }
        .onAppear {
            if Variant.screenshotMode,
               let pageValue = ProcessInfo.processInfo.environment["SCREENSHOT_PAGE"],
               let page = NavigationPage(snapshotValue: pageValue)
            {
                selection = page
            }
            environments.postReload()
        }
        .onChangeCompat(of: scenePhase) { newValue in
            if newValue == .active {
                environments.postReload()
            }
        }
        .onChangeCompat(of: selection) { newValue in
            if newValue == .logs {
                environments.connect()
            }
        }
        .globalChecks()
        .environment(\.selection, $selection)
        .environment(\.importProfile, $importProfile)
        .environment(\.importRemoteProfile, $importRemoteProfile)
    }
}
