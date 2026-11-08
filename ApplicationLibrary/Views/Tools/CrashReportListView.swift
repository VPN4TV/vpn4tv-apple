import Libbox
import Library
import SwiftUI

@MainActor
public struct CrashReportListView: View {
    @EnvironmentObject private var environments: ExtensionEnvironments
    @State private var isLoading = true
    @State private var alert: AlertState?
    @State private var confirmDeleteAll = false
    #if os(tvOS)
        @State private var showCrashTrigger = false
        @State private var selectedReport: CrashReport?
    #endif

    public init() {}

    private var manager: CrashReportManager {
        environments.crashReportManager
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
                                    CrashReportDetailView(report: report)
                                } label: {
                                    reportLabel(report)
                                }
                            #endif
                        }
                    }
                } header: {
                    Text("Reports")
                } footer: {
                    Text("You will receive a report when a crash occurs.")
                }
            }
        }
        .overlay {
            if isLoading {
                ProgressView()
            }
        }
        .onAppear {
            Task {
                await manager.refresh()
                isLoading = false
            }
        }
        .navigationTitle("Crash Report")
        .alert($alert)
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
                CrashReportDetailView(report: report)
                    .toolbar {
                        ToolbarItemGroup(placement: .topBarLeading) {
                            BackButton()
                        }
                    }
            }
        #endif
        #if os(tvOS)
        .navigationDestination(isPresented: $showCrashTrigger) {
            CrashTriggerView()
        }
        .toolbar {
            if Variant.inDebug {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        showCrashTrigger = true
                    } label: {
                        Image(systemName: "ant.fill")
                    }
                    .accessibilityLabel(Text("Crash Trigger"))
                }
            }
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
        }
        #else
        .toolbar {
                    // VPN4TV: outside debug builds Delete All was the menu's
                    // only item: a button of its own, with the trash (HIG,
                    // pull-down buttons: one or two items are buttons, not a
                    // menu; designing for iPhone Duo: the ellipsis is the
                    // system's overflow). It asks first, on the page. The menu
                    // stays for the debug builds' crash triggers.
                    if Variant.inDebug {
                        Menu {
                            if Variant.inDebug {
                                Menu {
                                    Menu("Application") {
                                        Button("Go Crash") {
                                            LibboxTriggerGoPanic()
                                        }
                                        Button("Native Crash") {
                                            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(200)) {
                                                fatalError("debug native crash")
                                            }
                                        }
                                    }
                                    if let profile = environments.extensionProfile {
                                        NetworkExtensionCrashMenu(profile: profile)
                                    }
                                    #if os(macOS)
                                        RootHelperCrashMenu()
                                    #endif
                                } label: {
                                    Label("Crash Trigger", systemImage: "ant.fill")
                                }
                            }
                            if !manager.reports.isEmpty {
                                Button(role: .destructive) {
                                    confirmDeleteAll = true
                                } label: {
                                    Label("Delete All", systemImage: "trash.fill")
                                }
                            }
                        } label: {
                            // VPN4TV: the system's «More», titled, not a
                            // symbol in a circle (HIG, toolbars: no borders).
                            Label("Others", systemImage: "ellipsis")
                        }
                    } else if !manager.reports.isEmpty {
                        Button(role: .destructive) {
                            confirmDeleteAll = true
                        } label: {
                            Label("Delete All", systemImage: "trash")
                        }
                    }
                }
        #endif
    }

    private func reportLabel(_ report: CrashReport) -> some View {
        ReportLabel(date: report.date, isRead: report.isRead, origin: report.origin)
    }
}

#if os(tvOS)
    private struct CrashTriggerView: View {
        @Environment(\.dismiss) private var dismiss
        @EnvironmentObject private var environments: ExtensionEnvironments

        var body: some View {
            Form {
                Section("Application") {
                    Button("Go Crash") {
                        LibboxTriggerGoPanic()
                    }
                    Button("Native Crash") {
                        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(200)) {
                            fatalError("debug native crash")
                        }
                    }
                }
                if let profile = environments.extensionProfile, profile.status.isConnectedStrict {
                    Section("NetworkExtension") {
                        Button("Go Crash") {
                            try? LibboxNewStandaloneCommandClient()?.triggerGoCrash()
                            dismiss()
                            Task {
                                try? await Task.sleep(nanoseconds: NSEC_PER_SEC)
                                await environments.crashReportManager.refresh()
                            }
                        }
                        Button("Native Crash") {
                            try? LibboxNewStandaloneCommandClient()?.triggerNativeCrash()
                            dismiss()
                            Task {
                                try? await Task.sleep(nanoseconds: NSEC_PER_SEC)
                                await environments.crashReportManager.refresh()
                            }
                        }
                    }
                }
            }
            .navigationTitle("Crash Trigger")
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    BackButton()
                }
            }
        }
    }
#else
    private struct NetworkExtensionCrashMenu: View {
        @EnvironmentObject private var environments: ExtensionEnvironments
        @ObservedObject var profile: ExtensionProfile

        var body: some View {
            if profile.status.isConnectedStrict {
                Menu("NetworkExtension") {
                    Button("Go Crash") {
                        try? LibboxNewStandaloneCommandClient()?.triggerGoCrash()
                        Task {
                            try? await Task.sleep(nanoseconds: NSEC_PER_SEC)
                            await environments.crashReportManager.refresh()
                        }
                    }
                    Button("Native Crash") {
                        try? LibboxNewStandaloneCommandClient()?.triggerNativeCrash()
                        Task {
                            try? await Task.sleep(nanoseconds: NSEC_PER_SEC)
                            await environments.crashReportManager.refresh()
                        }
                    }
                }
            }
        }
    }
#endif

#if os(macOS)
    private struct RootHelperCrashMenu: View {
        @EnvironmentObject private var environments: ExtensionEnvironments

        var body: some View {
            if Variant.useSystemExtension, HelperServiceManager.rootHelperStatus == .enabled {
                Menu("RootHelper") {
                    Button("Go Crash") {
                        try? RootHelperClient.shared.triggerGoCrash()
                        Task {
                            try? await Task.sleep(nanoseconds: NSEC_PER_SEC)
                            await environments.crashReportManager.refresh()
                        }
                    }
                    Button("Native Crash") {
                        try? RootHelperClient.shared.triggerNativeCrash()
                        Task {
                            try? await Task.sleep(nanoseconds: NSEC_PER_SEC)
                            await environments.crashReportManager.refresh()
                        }
                    }
                }
            }
        }
    }
#endif
