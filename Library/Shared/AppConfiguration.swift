import Foundation

public enum AppConfiguration {
    public static let packageName: String = {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "BasePackageIdentifier") as? String else {
            fatalError("Missing BasePackageIdentifier in Info.plist")
        }
        return value
    }()

    public static let appGroupID: String = {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String else {
            fatalError("Missing AppGroupIdentifier in Info.plist")
        }
        return value
    }()

    /// VPN4TV: the app's id in the App Store (the number in its apps.apple.com
    /// link), nil while the app is not in the store: Settings shows «Оценить в
    /// App Store» only once it is set.
    public static let appStoreID: String? = nil

    public static var teamID: String {
        guard let dotIndex = appGroupID.firstIndex(of: ".") else {
            fatalError("Invalid appGroupID format: \(appGroupID)")
        }
        return String(appGroupID[..<dotIndex])
    }

    // VPN4TV: the packet-tunnel appex bundle ids are capitalized + platform-
    // specific in the project (and registered as such: .Extension / .TVExtension
    // / .macOSExtension). These MUST match the embedded appex, or
    // NETunnelProviderManager fails to start with "the VPN app that uses the VPN
    // configuration is not installed".
    public static var extensionBundleID: String {
        #if os(tvOS)
            "\(packageName).TVExtension"
        #else
            "\(packageName).Extension"
        #endif
    }

    public static var systemExtensionBundleID: String {
        "\(packageName).macOSExtension"
    }

    #if os(macOS)
        /// After a system-extension replace, launchd keeps the previous version's per-version provider job
        /// registered and still owning the NEMachServiceName endpoint; it refuses to let the new version
        /// reclaim a fixed endpoint name, so the app reaches the dead old listener. The version suffix gives
        /// each build its own endpoint. Must equal NEMachServiceName in SystemExtension/Info.plist.
        /// VPN4TV: with the build number: two builds of one version had one name, and after the second one
        /// was installed the app had no servers, no log and no status until the Mac was restarted.
        public static var systemExtensionMachServiceName: String {
            systemExtensionMachServiceName(group: appGroupID, version: Bundle.main.version, build: CrashUpload.build)
        }

        static func systemExtensionMachServiceName(group: String, version: String, build: String) -> String {
            "\(group).system.\(version).\(build)"
        }
    #endif

    public static var packetTunnelBundleIDs: [String] {
        if extensionBundleID == systemExtensionBundleID {
            return [extensionBundleID]
        }
        return [extensionBundleID, systemExtensionBundleID]
    }

    public static var fileProviderDomainID: String {
        "\(packageName).workingdir"
    }

    public static var widgetControlKind: String {
        "\(packageName).widget.ServiceToggle"
    }

    /// VPN4TV: the status widget of the iPhone and the iPad (Home Screen, Lock
    /// Screen, StandBy): WidgetExtension/StatusWidget.swift has the same kind.
    public static var widgetStatusKind: String {
        "\(packageName).widget.Status"
    }

    public static var profileUTType: String {
        "\(packageName).profile"
    }

    public static var backgroundTaskID: String {
        "\(packageName).update_profiles"
    }

    public static var iCloudContainerID: String {
        "iCloud.\(packageName)"
    }

    #if os(macOS) || JAILBREAK
        public static var rootHelperBundleID: String {
            "\(packageName).helper"
        }

        public static var rootHelperMachService: String {
            "\(appGroupID).helper"
        }
    #endif
}
