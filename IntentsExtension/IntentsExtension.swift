import AppIntents
// VPN4TV: main() of AppExtension, visible to @main with member import visibility.
import ExtensionFoundation
import Foundation
import Libbox
import Library

@main
struct IntentsExtension: AppIntentsExtension {
    /// VPN4TV: the core's paths as the app sets them (ApplicationDelegate):
    /// the running core's command server is reached through the shared
    /// directory, by Connect to Server (the switch), the status card (the
    /// server) and Stop (the service's close before the tunnel stops).
    init() {
        let options = LibboxSetupOptions()
        options.basePath = FilePath.sharedDirectory.relativePath
        options.workingPath = FilePath.workingDirectory.relativePath
        options.tempPath = FilePath.cacheDirectory.relativePath
        var error: NSError?
        LibboxSetup(options, &error)
        if let error {
            NSLog("IntentsExtension: setup error: \(error.localizedDescription)")
        }
    }
}

/// VPN4TV: the intents and entities the app names too (Start, Stop, Connect to
/// Server, keys and servers) live in Library; this extension registers them,
/// and only it: the app has no App Intents package, so the system runs them
/// here and never launches the app for them.
@available(iOS 17.0, macOS 14.0, *)
struct IntentsExtensionPackage: AppIntentsPackage {
    static var includedPackages: [any AppIntentsPackage.Type] {
        [VPN4TVIntentsPackage.self]
    }
}
