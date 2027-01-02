import Foundation

#if os(macOS)
    public enum MenuBarExtraSpeedMode: Int, CaseIterable {
        case disabled = 0
        case enabled = 1
        case unified = 2

        public var name: String {
            switch self {
            case .disabled:
                return NSLocalizedString("Disabled", comment: "")
            case .enabled:
                return NSLocalizedString("Separate (↑/↓)", comment: "")
            case .unified:
                return NSLocalizedString("Combined", comment: "")
            }
        }
    }
#endif

public enum SharedPreferences {
    // VPN4TV: the widgets learn of a change of key wherever it is made
    // (a shortcut that starts with another key included): VPN4TVWidgetState.
    public static let selectedProfileID = Preference<Int64>("selected_profile_id", defaultValue: -1, onSet: { id in
        VPN4TVWidgetState.selectedKeyChanged(id)
    })

    // VPN4TV: stable per-install hardware id, sent with subscription/poll requests.
    public static let vpn4tvHwid = Preference<String>("vpn4tv_hwid", defaultValue: "")

    #if os(iOS)
        private static let excludeLocalNetworksByDefault = true
    #elseif os(macOS)
        private static let excludeLocalNetworksByDefault = false
    #endif

    #if !os(tvOS)
        public static let includeAllNetworks = Preference<Bool>("include_all_networks", defaultValue: false)
        public static let excludeAPNs = Preference<Bool>("exclude_apns", defaultValue: true)
        public static let excludeLocalNetworks = Preference<Bool>("exclude_local_networks", defaultValue: excludeLocalNetworksByDefault)
        public static let excludeCellularServices = Preference<Bool>("exclude_cellular_services", defaultValue: true)
        public static let enforceRoutes = Preference<Bool>("enforce_routes", defaultValue: false)
        public static let excludeDeviceCommunication = Preference<Bool>("exclude_device_communication", defaultValue: true)

    #endif

    public static func resetPacketTunnel() async {
        #if !os(tvOS)
            let names = [
                includeAllNetworks.name,
                excludeAPNs.name,
                excludeLocalNetworks.name,
                excludeCellularServices.name,
                enforceRoutes.name,
                excludeDeviceCommunication.name,
            ]
            try? await batchDelete(names)
        #endif
    }

    public static let maxLogLines = Preference<Int>("max_log_lines", defaultValue: 300)

    #if os(macOS)
        public static let oomKillerEnabled = Preference<Bool>("oom_killer_enabled", defaultValue: false)
        public static let oomMemoryLimitMB = Preference<Int>("oom_memory_limit_mb", defaultValue: 50)
        public static let oomKillerKillConnections = Preference<Bool>("oom_killer_kill_connections", defaultValue: false)
    #endif

    #if os(macOS)
        public static let showMenuBarExtra = Preference<Bool>("show_menu_bar_extra", defaultValue: true)
        public static let menuBarExtraInBackground = Preference<Bool>("menu_bar_extra_in_background", defaultValue: false)
        public static let menuBarExtraSpeedMode = Preference<Int>("menu_bar_extra_speed_mode_1", defaultValue: MenuBarExtraSpeedMode.enabled.rawValue)
        public static let startedByUser = Preference<Bool>("started_by_user", defaultValue: false)

        public static func resetMacOS() async {
            try? await batchDelete([
                showMenuBarExtra.name,
                menuBarExtraInBackground.name,
                menuBarExtraSpeedMode.name,
            ])
        }
    #endif

    #if os(iOS)
        public static let networkPermissionRequested = Preference<Bool>("network_permission_requested", defaultValue: false)
    #endif

    public static let systemProxyEnabled = Preference<Bool>("system_proxy_enabled", defaultValue: true)

    // VPN4TV: FakeDNS control. `fakeDnsEnabled` is the user toggle (default on —
    // needed to bypass DNS blocking). `fakeDnsAutoDisabled` is a session flag set
    // by the post-connect health self-heal when the fakeip path is provably
    // broken but the proxy is alive; both cause stripFakeDns in prepareStartOptions.
    // Cleared by ExtensionProfile.start (a start the user asks for) and by the toggle.
    public static let fakeDnsEnabled = Preference<Bool>("fake_dns_enabled", defaultValue: true)
    public static let fakeDnsAutoDisabled = Preference<Bool>("fake_dns_auto_disabled", defaultValue: false)
    // VPN4TV: LAN destinations go direct (ConfigTransforms.injectBypassLanRule);
    // default on, like Android.
    public static let bypassLan = Preference<Bool>("bypass_lan", defaultValue: true)
    #if os(macOS)
        // VPN4TV: chosen programs past the VPN, or only they through it (PerApp): the mode, and the paths of their bundles.
        public static let perAppMode = Preference<String>("per_app_mode", defaultValue: PerApp.Mode.off.rawValue)
        public static let perAppBundles = Preference<[String]>("per_app_bundles", defaultValue: [])
        public static let perAppTakenOver = Preference<Bool>("per_app_taken_over", defaultValue: false)
    #endif
    // VPN4TV: "Everything through VPN", the off switch of Russia direct
    // (RussiaDirect). Off by default: Russian sites and services go direct, for
    // everyone without a question, updated installs included. On by default in
    // Ukrainian time zones, where Russian sites are blocked locally, until the
    // user picks a side: the default is read anew while the key has no entry.
    // To re-default everyone later, rename the key.
    public static var allThroughVpn: Preference<Bool> {
        Preference<Bool>("all_through_vpn", defaultValue: RussiaDirect.inUkrainianTimeZone())
    }

    // VPN4TV: session flag set by the app's dns-ru self-check
    // (RussiaDirectDnsCheck) when Yandex does not answer through the tunnel
    // while the proxy does: Russian names then resolve through dns-direct.
    // Cleared by a start the user asks for (ExtensionProfile.start), like fakeDnsAutoDisabled.
    public static let ruDirectDnsFallback = Preference<Bool>("ru_direct_dns_fallback", defaultValue: false)

    // VPN4TV: App Store purchases (StoreKeys, StoreBilling), as Android's
    // playPurchases, playAccountId, playRestoredAt and playCountry: what the
    // head said about this device's purchases by key link (JSON), the random
    // id of this installation given to StoreKit as appAccountToken, when the
    // account's subscriptions were last sent to the head, and the App Store
    // country StoreKit gave last time.
    public static let storePurchases = Preference<String>("store_purchases", defaultValue: "")
    public static let storeAccountToken = Preference<String>("store_account_token", defaultValue: "")
    public static let storeRestoredAt = Preference<Double>("store_restored_at", defaultValue: 0)
    public static let storeCountry = Preference<String>("store_country", defaultValue: "")

    // VPN4TV: the build whose generator shape the saved configs were last brought
    // to (SavedConfigUpgrade runs ConfigUpgrade once when the build changes).
    public static let savedConfigUpgradeBuild = Preference<String>("saved_config_upgrade_build", defaultValue: "")

    #if os(tvOS)
        public static let commandServerPort = Preference<Int32>("command_server_port", defaultValue: 0)
        public static let commandServerSecret = Preference<String>("command_server_secret", defaultValue: "")
    #endif

    // Profile Override (Settings › Routes). VPN4TV: without upstream's "Hide
    // VPN Icon" (exclude_default_route), which hid the system's VPN icon
    // through the routes (App Review 2.5.9).

    public static let autoRouteUseSubRangesByDefault = Preference<Bool>("auto_route_use_sub_ranges_by_default", defaultValue: false)
    public static let excludeAPNsRoute = Preference<Bool>("exclude_apple_push_notification_services", defaultValue: false)

    public static func resetProfileOverride() async {
        try? await batchDelete([autoRouteUseSubRangesByDefault.name, excludeAPNsRoute.name])
    }

    // Connections Filter

    public static let connectionStateFilter = Preference<Int>("connection_state_filter", defaultValue: 0)
    public static let connectionSort = Preference<Int>("connection_sort", defaultValue: 0)

    // Remote Control

    public static let activeRemoteServerID = Preference<Int64>("active_remote_server_id", defaultValue: 0)

    // On Demand Rules

    public static let alwaysOn = Preference<Bool>("always_on", defaultValue: false)
    public static let onDemandEnabled = Preference<Bool>("on_demand_enabled", defaultValue: false)
    public static let onDemandRules = Preference<[OnDemandRule]>("on_demand_rules", defaultValue: [])

    public static func resetOnDemandRules() async throws {
        try await batchDelete([alwaysOn.name, onDemandEnabled.name, onDemandRules.name])
    }

    // Update (macOS standalone)

    #if os(macOS)
        public static let checkUpdateEnabled = Preference<Bool>("check_update_enabled", defaultValue: true)
        /// VPN4TV: trial builds too (MacUpdateFeed).
        public static let earlyVersions = Preference<Bool>("vpn4tv_early_versions", defaultValue: false)
        public static let lastShownUpdateVersion = Preference<String>("last_shown_update_version", defaultValue: "")
        /// VPN4TV: the update took the VPN down: the new app brings it up again.
        public static let connectAfterUpdate = Preference<Bool>("connect_after_update", defaultValue: false)
    #endif

    // Core

    public static let disableDeprecatedWarnings = Preference<Bool>("disable_deprecated_warnings", defaultValue: false)

    // Tools

    public static let nqConfigURL = Preference<String>("nq_config_url", defaultValue: "")
    public static let nqSerial = Preference<Bool>("nq_serial", defaultValue: false)
    public static let nqHttp3 = Preference<Bool>("nq_http3", defaultValue: false)
    public static let nqMaxRuntime = Preference<Int>("nq_max_runtime", defaultValue: 30)
    public static let stunServer = Preference<String>("stun_server", defaultValue: "")
    public static let tailscaleSSHRememberedUsernames = Preference<[String: String]>("tailscale_ssh_remembered_usernames", defaultValue: [:])
    public static let tailscaleSSHRememberedTerminalTypes = Preference<[String: String]>("tailscale_ssh_remembered_terminal_types", defaultValue: [:])
    public static let tailscaleSSHQuickConnectPeers = Preference<Set<String>>("tailscale_ssh_quick_connect_peers", defaultValue: [])
    #if os(macOS)
        public static let tailscaleSSHForwardAgent = Preference<Bool>("tailscale_ssh_forward_agent", defaultValue: false)
    #endif
    public static let tailscaleSSHGhosttyLightTheme = Preference<String>("tailscale_ssh_ghostty_light_theme", defaultValue: "Alabaster")
    public static let tailscaleSSHGhosttyDarkTheme = Preference<String>("tailscale_ssh_ghostty_dark_theme", defaultValue: "Afterglow")
    public static let tailscaleSSHGhosttyLightConfig = Preference<String>("tailscale_ssh_ghostty_light_config", defaultValue: "")
    public static let tailscaleSSHGhosttyDarkConfig = Preference<String>("tailscale_ssh_ghostty_dark_config", defaultValue: "")
    public static let tailscaleSSHTerminalFontFollowTheme = Preference<Bool>("tailscale_ssh_terminal_font_follow_theme", defaultValue: true)
    public static let tailscaleSSHTerminalFontFamily = Preference<String>("tailscale_ssh_terminal_font_family", defaultValue: "")
    #if os(macOS)
        public static let tailscaleSSHTerminalFontSize = Preference<Double>("tailscale_ssh_terminal_font_size", defaultValue: 13)
    #else
        public static let tailscaleSSHTerminalFontSize = Preference<Double>("tailscale_ssh_terminal_font_size", defaultValue: 10)
    #endif

    // Dashboard

    public static let enabledDashboardCards = Preference<[String]>("enabled_dashboard_cards", defaultValue: [])
    public static let dashboardCardOrder = Preference<[String]>("dashboard_card_order", defaultValue: [])
}
