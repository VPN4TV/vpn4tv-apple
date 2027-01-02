import AppKit
import ApplicationLibrary
import Libbox
import Library
import SwiftUI

@MainActor
public class MainViewModel: BaseViewModel {
    @Published public var selection: NavigationPage
    @Published public var importProfile: LibboxProfileContent?
    @Published public var importRemoteProfile: LibboxImportRemoteProfile?
    private weak var environments: ExtensionEnvironments?
    /// The import of the last link opened.
    private var arriving: Task<Void, Never>?

    public init(selection: NavigationPage = .dashboard) {
        self.selection = selection
        super.init()
    }

    public func onAppear(environments: ExtensionEnvironments) {
        self.environments = environments
        environments.postReload()
        #if !DEBUG
            if Variant.useSystemExtension {
                checkApplicationPath()
            }
        #endif
    }

    public func onControlActiveStateChange(_ newValue: ControlActiveState, environments: ExtensionEnvironments) {
        if newValue != .inactive {
            environments.postReload()
        }
    }

    public func onSelectionChange(_ newValue: NavigationPage, environments: ExtensionEnvironments) {
        if newValue == .logs {
            environments.connect()
        }
    }

    public func openSettings() {
        selection = .settings
    }

    public func openURL(_ url: URL) {
        // VPN4TV: as on the iPhone (SFI's MainView).
        KeyArrivals.shared.offered()
        if url.host == "import-remote-profile" {
            var error: NSError?
            importRemoteProfile = LibboxParseRemoteProfileImportLink(url.absoluteString, &error)
            if let error {
                alert = AlertState(action: "parse remote profile import link", error: error)
            }
        } else if url.pathExtension == "bpf" {
            Task {
                await importURLProfile(url)
            }
        } else if KeyFile.isOne(url) {
            arrive("import profile") {
                let file = try KeyFile.read(url)
                try await ManualImporter.importText(file.key, name: file.name)
            }
        } else if ProxyURIImporter.canHandle(url) {
            arrive("import profile from URL") { try await ProxyURIImporter.importURL(url) }
        } else {
            alert = AlertState(errorMessage: String(localized: "Handled unknown URL \(url.absoluteString)"))
        }
    }

    /// VPN4TV: a key dropped on the window.
    public func add(_ key: String, name: String?) {
        KeyArrivals.shared.offered()
        arrive("import profile") { try await ManualImporter.importText(key, name: name) }
    }

    /// VPN4TV: as on the iPhone (SFI's MainView): the add-key screen does not
    /// open over a key on its way. Several one after another: the key selected
    /// in the end is the last one opened, not the one that took longest.
    private func arrive<T>(_ action: String, _ add: @escaping () async throws -> T) {
        KeyArrivals.shared.expect()
        let before = arriving
        arriving = Task {
            await before?.value
            defer { KeyArrivals.shared.settled() }
            do {
                _ = try await add()
                environments?.profileUpdate.send()
                environments?.selectedProfileUpdate.send()
            } catch {
                alert = AlertState(action: action, error: error)
            }
        }
    }

    private func importURLProfile(_ url: URL) async {
        do {
            importProfile = try await url.withSecurityScopedAccess {
                try await .from(readURL(url))
            }
        } catch {
            alert = AlertState(action: "import profile from URL", error: error)
        }
    }

    private nonisolated func readURL(_ url: URL) async throws -> Data {
        try Data(contentsOf: url)
    }

    private func checkApplicationPath() {
        let directoryName = URL(filePath: Bundle.main.bundlePath).deletingLastPathComponent().pathComponents.last
        if directoryName != "Applications" {
            alert = AlertState(
                title: String(localized: "Wrong application location"),
                message: String(localized: "This app needs to be placed under the Applications folder to work."),
                primaryButton: .default(String(localized: "Move to Applications")) { [self] in
                    moveToApplications()
                },
                secondaryButton: .cancel(String(localized: "Quit")) {
                    NSWorkspace.shared.selectFile(Bundle.main.bundlePath, inFileViewerRootedAtPath: "")
                    ApplicationDelegate.handOver()
                }
            )
        }
    }

    private func moveToApplications() {
        let source = Bundle.main.bundlePath
        let appName = URL(filePath: source).lastPathComponent
        let dest = "/Applications/\(appName)"

        let script = """
        do shell script "rm -rf '\(dest)'; mv '\(source)' '\(dest)'" with administrator privileges
        """

        var error: NSDictionary?
        guard let appleScript = NSAppleScript(source: script) else { return }
        appleScript.executeAndReturnError(&error)

        if let error {
            let msg = error[NSAppleScript.errorMessage] as? String ?? "Unknown error"
            alert = AlertState(errorMessage: msg)
            return
        }

        let url = URL(filePath: dest)
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
        ApplicationDelegate.handOver()
    }
}
