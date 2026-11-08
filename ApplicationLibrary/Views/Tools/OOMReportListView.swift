import Libbox
import Library
import SwiftUI

@MainActor
public struct OOMReportListView: View {
    @EnvironmentObject private var environments: ExtensionEnvironments
    @State private var isLoading = true
    @State private var confirmDeleteAll = false
    #if os(tvOS)
        @State private var selectedReport: OOMReport?
    #endif
    #if !os(tvOS)
        /// Fetch Memory Report's refusal (the page's actions, OOMReportActions),
        /// and on the Mac the restart's error.
        @State private var alert: AlertState?
    #endif
    #if os(macOS)
        @State private var oomKillerEnabled = false
        @State private var oomMemoryLimitMB = 50
        @State private var oomKillerKillConnections = false
    #endif

    public init() {}

    private var manager: OOMReportManager {
        environments.oomReportManager
    }

    public var body: some View {
        FormView {
            if !isLoading {
                Section {
                    if manager.reports.isEmpty {
                        Text("Empty")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(manager.reports) { report in
                            #if os(tvOS)
                                Button {
                                    selectedReport = report
                                } label: {
                                    reportLabel(report)
                                }
                            #else
                                FormNavigationLink {
                                    OOMReportDetailView(report: report)
                                } label: {
                                    reportLabel(report)
                                }
                            #endif
                        }
                    }
                } header: {
                    Text("Reports")
                } footer: {
                    #if os(macOS)
                        Text("When memory limit is enabled, you will receive a report if the service memory exceeds the limit. You can also manually trigger report collection.")
                    #else
                        Text("You will receive a report when the service runs out of memory. You can also manually trigger report collection.")
                    #endif
                }

                #if os(macOS)
                    Section {
                        FormToggle("Enable Memory Limit", """
                        Provide a soft memory limit for the service. The service will perform multiple processes to try to stay within this memory limit.
                        """, $oomKillerEnabled) { newValue in
                            await SharedPreferences.oomKillerEnabled.set(newValue)
                            await restartService()
                        }

                        if oomKillerEnabled {
                            Picker("Memory Limit", selection: $oomMemoryLimitMB) {
                                ForEach(Self.memoryLimitOptions, id: \.self) { value in
                                    Text(VTFormatMemoryBytes(Int64(value) * 1024 * 1024))
                                        .tag(value)
                                }
                            }
                            .onChange(of: oomMemoryLimitMB) { _ in
                                Task {
                                    await SharedPreferences.oomMemoryLimitMB.set(oomMemoryLimitMB)
                                    await restartService()
                                }
                            }

                            FormToggle("Kill Connections", """
                            Kill all connections to free memory when the service memory exceeds the limit.
                            """, $oomKillerKillConnections) { newValue in
                                await SharedPreferences.oomKillerKillConnections.set(newValue)
                                await restartService()
                            }
                        }
                    } header: {
                        Text("Settings")
                    }
                #endif
            }
        }
        #if !os(tvOS)
        // On the list itself: when the actions change (the first report, or
        // none left) only the list is laid out anew, not the alert, the
        // question or onAppear.
        .modifier(OOMReportActions(
            canFetch: environments.extensionProfile != nil,
            canDeleteAll: !manager.reports.isEmpty,
            fetch: {
                guard let profile = environments.extensionProfile else { return }
                triggerOOMReport(profile: profile, manager: manager, alert: &alert)
            },
            deleteAll: { confirmDeleteAll = true }
        ))
        #endif
        .overlay {
            if isLoading {
                ProgressView()
            }
        }
        .onAppear {
            Task {
                await manager.refresh()
                #if os(macOS)
                    oomKillerEnabled = await SharedPreferences.oomKillerEnabled.get()
                    let storedLimit = await SharedPreferences.oomMemoryLimitMB.get()
                    if Self.memoryLimitOptions.contains(storedLimit) {
                        oomMemoryLimitMB = storedLimit
                    } else {
                        oomMemoryLimitMB = Self.memoryLimitOptions.first!
                        await SharedPreferences.oomMemoryLimitMB.set(oomMemoryLimitMB)
                    }
                    oomKillerKillConnections = await SharedPreferences.oomKillerKillConnections.get()
                #endif
                isLoading = false
            }
        }
        .navigationTitle("OOM Report")
        #if !os(tvOS)
            .alert($alert)
        #endif
        // VPN4TV: every report goes at once and for good: it asks first (HIG,
        // pull-down buttons: confirm a destructive item). On the page, not on
        // the menu, which the bar may move into its overflow.
        .confirmationDialog("Delete all reports?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
            Button("Delete All", role: .destructive) {
                Task {
                    await manager.deleteAll()
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        #if os(tvOS)
        .navigationDestination(item: $selectedReport) { report in
            OOMReportDetailView(report: report)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        BackButton()
                    }
                }
        }
        #endif
        #if os(tvOS)
        .toolbar {
            if !manager.reports.isEmpty {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        confirmDeleteAll = true
                    } label: {
                        Image(systemName: "trash.fill")
                    }
                    .tint(.red)
                    .accessibilityLabel(Text("Delete All"))
                }
            }
            if let profile = environments.extensionProfile {
                ToolbarItem(placement: .confirmationAction) {
                    OOMReportTriggerButton(manager: manager, profile: profile)
                }
            }
        }
        #endif
    }

    private func reportLabel(_ report: OOMReport) -> some View {
        ReportLabel(date: report.date, isRead: report.isRead, origin: report.origin)
    }

    #if os(macOS)
        private static let memoryLimitOptions = [50, 100, 200, 300, 500, 750, 1024]

        private func restartService() async {
            guard let profile = environments.extensionProfile, profile.status.isConnected else {
                return
            }
            do {
                try await profile.restart()
            } catch {
                alert = AlertState(action: "restart service", error: error)
            }
        }
    #endif
}

#if os(tvOS)
    private struct OOMReportTriggerButton: View {
        let manager: OOMReportManager
        @ObservedObject var profile: ExtensionProfile
        @State private var alert: AlertState?

        var body: some View {
            Button {
                triggerOOMReport(profile: profile, manager: manager, alert: &alert)
            } label: {
                Image(systemName: "memorychip")
            }
            .accessibilityLabel(Text("Fetch Memory Report"))
            .alert($alert)
        }
    }
#else
    /// VPN4TV: the list's two actions, Fetch Memory Report (with a VPN
    /// configuration) and Delete All (with reports; it asks first, on the
    /// page). One of them is a button of its own (HIG, pull-down buttons: one
    /// or two items are buttons, not a menu). Both go into the system's
    /// overflow menu on iOS 27 and later (HIG, designing for iPhone Duo: our
    /// overflow actions in the system's, whose ellipsis is its own); before
    /// that and on the Mac, which have no such menu, into «Другое».
    private struct OOMReportActions: ViewModifier {
        let canFetch: Bool
        let canDeleteAll: Bool
        let fetch: @MainActor () -> Void
        let deleteAll: @MainActor () -> Void

        func body(content: Content) -> some View {
            if canFetch, canDeleteAll {
                #if os(iOS)
                    if #available(iOS 27.0, *) {
                        content.toolbarOverflowMenu {
                            fetchButton
                            deleteAllButton(systemImage: "trash.fill")
                        }
                    } else {
                        content.toolbar { othersMenu }
                    }
                #else
                    content.toolbar { othersMenu }
                #endif
            } else if canFetch {
                content.toolbar { fetchButton }
            } else if canDeleteAll {
                content.toolbar { deleteAllButton(systemImage: "trash") }
            } else {
                content
            }
        }

        private var fetchButton: some View {
            Button(action: fetch) {
                Label("Fetch Memory Report", systemImage: "memorychip")
            }
        }

        private func deleteAllButton(systemImage: String) -> some View {
            Button(role: .destructive, action: deleteAll) {
                Label("Delete All", systemImage: systemImage)
            }
        }

        private var othersMenu: some View {
            Menu {
                fetchButton
                deleteAllButton(systemImage: "trash.fill")
            } label: {
                // VPN4TV: the system's «More», titled, not a symbol in a
                // circle (HIG, toolbars: no borders).
                Label("Others", systemImage: "ellipsis")
            }
        }
    }
#endif

@MainActor
private func triggerOOMReport(profile: ExtensionProfile, manager: OOMReportManager, alert: inout AlertState?) {
    guard profile.status.isConnectedStrict else {
        // VPN4TV: what happened, and what to do (the extension writes it).
        alert = AlertState(errorTitle: String(localized: "Couldn't Get the Report"), message: String(localized: "Connect the VPN first."))
        return
    }
    try? LibboxNewStandaloneCommandClient()?.triggerOOMReport()
    Task {
        try? await Task.sleep(nanoseconds: NSEC_PER_SEC)
        await manager.refresh()
    }
}
