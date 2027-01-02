import ApplicationLibrary
import Libbox
import Library
import NetworkExtension
import SwiftUI

public struct MacApplication: Scene {
    @State private var isInitialized = false
    @State private var showMenuBarExtra = false
    @State private var menuBarExtraSpeedMode = MenuBarExtraSpeedMode.enabled.rawValue
    @StateObject private var environments = ExtensionEnvironments()
    @StateObject private var updateManager = UpdateManager()
    @State private var statusBarController: StatusBarController?

    private let profileEditor: (Binding<String>, Bool) -> AnyView = { text, isEditable in
        AnyView(ProfileEditorWrapperView(text: text, isEditable: isEditable))
    }

    public init() {}
    public var body: some Scene {
        Window(Variant.applicationName, id: "main", content: {
            MainView()
                .onAppear {
                    Task {
                        await initialize()
                    }
                }
                .environment(\.showMenuBarExtra, $showMenuBarExtra)
                .environment(\.menuBarExtraSpeedMode, $menuBarExtraSpeedMode)
                .vpn4tvAppearance()
                .environmentObject(environments)
                .environmentObject(updateManager)
                .sheet(isPresented: $updateManager.isUpdateSheetPresented, onDismiss: {
                    updateManager.dismissUpdateSheet()
                }) {
                    UpdateSheet(updateManager: updateManager)
                        .vpn4tvReportsErrors(environments)
                        .environmentObject(environments)
                }
                .alert($updateManager.notice)
                .onChangeCompat(of: showMenuBarExtra) { newValue in
                    statusBarController?.updateVisibility(newValue)
                    Task {
                        await SharedPreferences.showMenuBarExtra.set(newValue)
                    }
                }
                .onChangeCompat(of: menuBarExtraSpeedMode) { newValue in
                    statusBarController?.updateSpeedMode(newValue)
                    Task {
                        await SharedPreferences.menuBarExtraSpeedMode.set(newValue)
                    }
                }
                .vpn4tvReportsErrors(environments)
        })
        .windowResizability(.contentSize)
        .commands {
            if showMenuBarExtra {
                CommandGroup(replacing: .appTermination) {
                    Button("Quit \(Variant.applicationName)") {
                        hide(closeApp: true)
                    }
                    .keyboardShortcut("q", modifiers: [.command])
                }
                CommandGroup(replacing: .saveItem) {
                    Button("Close") {
                        hide(closeApp: false)
                    }
                    .keyboardShortcut("w", modifiers: [.command])
                }
            }
            if Variant.useSystemExtension {
                // VPN4TV: under About, where a Mac app that updates itself has
                // it; in Settings › App alone it was not found.
                CommandGroup(after: .appInfo) {
                    Button("Check Update") {
                        Task {
                            await openMainWindowIfNeeded()
                            await updateManager.checkByHand()
                        }
                    }
                    .disabled(updateManager.isChecking)
                }
            }
            SidebarCommands()
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    environments.openSettings.send()
                }
                .keyboardShortcut(",", modifiers: [.command])
            }
        }

        WindowGroup(for: EditProfileContentView.Context.self) { $context in
            EditProfileContentWindow(context: context)
                .environment(\.profileEditor, profileEditor)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 700, height: 500)
    }

    private func initialize() async {
        guard !isInitialized else { return }
        isInitialized = true
        showMenuBarExtra = await SharedPreferences.showMenuBarExtra.get()
        menuBarExtraSpeedMode = await SharedPreferences.menuBarExtraSpeedMode.get()
        statusBarController = StatusBarController(environments: environments)
        statusBarController?.updateVisibility(showMenuBarExtra)
        statusBarController?.updateSpeedMode(menuBarExtraSpeedMode)

        if Variant.useSystemExtension {
            updateManager.start {
                await openMainWindowIfNeeded()
                await updateManager.showUpdateSheet()
            }
            await connectAfterUpdate()
        }
    }

    /// VPN4TV: the update turned the VPN off (UpdateManager): the new app turns
    /// it on again, by Home's own profile, whose button shows it.
    private func connectAfterUpdate() async {
        guard await SharedPreferences.connectAfterUpdate.get() else { return }
        await SharedPreferences.connectAfterUpdate.set(false)
        for _ in 0 ..< 100 where environments.extensionProfile == nil {
            try? await Task.sleep(for: .milliseconds(100))
        }
        do {
            try await environments.extensionProfile?.start()
        } catch {
            NSLog("connect after the update: \(error.localizedDescription)")
        }
    }

    private func openMainWindowIfNeeded() async {
        let mainWindow = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" })
        let shouldActivate = NSApp.activationPolicy() == .accessory || !(mainWindow?.isVisible ?? false) || !NSApp.isActive
        guard shouldActivate else { return }

        NSApp.setActivationPolicy(.regular)
        mainWindow?.makeKeyAndOrderFront(nil)
        if let dockApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first {
            dockApp.activate()
            try? await Task.sleep(for: .milliseconds(100))
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    private func hide(closeApp: Bool) {
        Task {
            // With the tray shown, quitting/closing hides to the tray; without
            // it, behave like a normal app.
            if await SharedPreferences.showMenuBarExtra.get() {
                hide0(closeApp: closeApp)
            } else {
                if closeApp {
                    NSApp.terminate(nil)
                } else {
                    NSApp.keyWindow?.close()
                }
            }
        }
    }

    private func hide0(closeApp: Bool) {
        if closeApp || NSApp.keyWindow?.identifier?.rawValue == "main" {
            let transformState = ProcessApplicationTransformState(kProcessTransformToUIElementApplication)
            var psn = ProcessSerialNumber(highLongOfPSN: 0, lowLongOfPSN: UInt32(kCurrentProcess))
            TransformProcessType(&psn, transformState)
            NSApp.setActivationPolicy(.accessory)
        }
        NSApp.keyWindow?.close()
    }
}
