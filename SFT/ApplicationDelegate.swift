import ApplicationLibrary
import Foundation
import Libbox
import Library
import TVServices
import UIKit

class ApplicationDelegate: NSObject, UIApplicationDelegate {
    func application(_: UIApplication, didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // VPN4TV: the Top Shelf's row of servers (TopShelfExtension) is asked
        // for again whenever what it shows changes (VPN4TVTopShelf).
        VPN4TVTopShelf.contentDidChange = {
            TVTopShelfContentProvider.topShelfContentDidChange()
        }
        LibboxPrepareCrashSignalHandlers()
        NativeCrashReporter.installForCurrentProcess()
        LibboxReinstallCrashSignalHandlers()
        NSLog("Here I stand")
        let options = LibboxSetupOptions()
        options.basePath = FilePath.sharedDirectory.relativePath
        options.workingPath = FilePath.workingDirectory.relativePath
        options.tempPath = FilePath.cacheDirectory.relativePath
        var port = SharedPreferences.commandServerPort.getBlocking()
        var secret = SharedPreferences.commandServerSecret.getBlocking()
        if port == 0 || secret.isEmpty {
            var error: NSError?
            LibboxAvailablePort(7990, &port, &error)
            if let error {
                port = 7990
                NSLog("Failed to get available port for control server: \(error.localizedDescription)")
            }
            secret = VTRandomHex(16)
            Task {
                await SharedPreferences.commandServerPort.set(port)
                await SharedPreferences.commandServerSecret.set(secret)
            }
        }
        options.commandServerListenPort = port
        options.commandServerSecret = secret
        options.crashReportSource = "Application"
        var error: NSError?
        LibboxSetup(options, &error)
        if let error {
            NSLog("setup service error: \(error.localizedDescription)")
        }
        do {
            try ApplicationLocale.apply()
        } catch {
            NSLog("failed to set locale: \(error)")
        }
        setup()
        return true
    }

    private func setup() {
        do {
            try UIProfileUpdateTask.configure()
            NSLog("setup background task success")
        } catch {
            NSLog("setup background task error: \(error.localizedDescription)")
        }
    }
}
