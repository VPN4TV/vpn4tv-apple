import AppKit
import Combine
import CoreText
import Foundation
import Libbox
import Library

@MainActor
public class StatusBarController: NSObject, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private var menuIcon: NSImage?
    private var isIconOnlyMode = true
    private let environments: ExtensionEnvironments
    private var commandClient: CommandClient?
    private var cancellables = Set<AnyCancellable>()
    private var statusCancellable: AnyCancellable?
    private var speedMode: MenuBarExtraSpeedMode = .enabled
    private var statusItemTitle: String?
    private var statusItemIsHighlighted = false
    private var statusItemTextModeSize: NSSize?

    private enum StatusItemLayout {
        static let horizontalPadding: CGFloat = 8
        static let verticalPadding: CGFloat = 2
        static let spacing: CGFloat = 6
        static let lineHeight: CGFloat = 9
        static let fontSize: CGFloat = 8.75
        static let textWidth: CGFloat = 42
        static let unifiedLineHeight: CGFloat = 11
        static let unifiedFontSize: CGFloat = 10.5
    }

    private var menu: NSMenu?
    private var headerItem: NSMenuItem?
    private var headerView: StatusBarHeaderView?
    private var urlTestAllItem: NSMenuItem?
    private var urlTestAllView: StatusBarURLTestView?
    /// VPN4TV: the servers, by country.
    private lazy var servers = StatusBarServersMenu { [weak self] in self?.selectServer($0) }
    private var groupsItem: NSMenuItem?
    private var profilesItem: NSMenuItem?
    private var currentGroups: [LibboxOutboundGroup] = []
    private var isURLTestingAll = false

    public init(environments: ExtensionEnvironments) {
        self.environments = environments
        super.init()
        #if DEBUG
            Self.shown = self
        #endif
        observeProfile()
        Task {
            await initialize()
        }
    }

    private func initialize() async {
        let showMenuBarExtra = await SharedPreferences.showMenuBarExtra.get()
        speedMode = await MenuBarExtraSpeedMode(rawValue: SharedPreferences.menuBarExtraSpeedMode.get()) ?? .enabled
        updateVisibility(showMenuBarExtra)
    }

    public func updateVisibility(_ show: Bool) {
        if show {
            createStatusItem()
        } else {
            destroyStatusItem()
        }
    }

    /// VPN4TV: there is an icon and there was room for it. Those that do not fit
    /// beside the notch have a window as well, but nobody sees them.
    public var isSeen: Bool {
        statusItem?.button?.window?.occlusionState.contains(.visible) ?? false
    }

    public func updateSpeedMode(_ mode: Int) {
        speedMode = MenuBarExtraSpeedMode(rawValue: mode) ?? .enabled
        updateCommandClient()
    }

    private func createStatusItem() {
        guard statusItem == nil else { return }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        let button = statusItem!.button!
        button.title = ""
        button.imagePosition = .imageOnly
        if let image = NSImage(named: "MenuIcon") {
            image.isTemplate = true
            menuIcon = image
        }
        button.image = renderStatusItemIconOnlyImage(highlighted: statusItemIsHighlighted)
        statusItem!.length = statusItemIconOnlyImageSize().width
        isIconOnlyMode = true

        menu = NSMenu()
        menu!.delegate = self
        statusItem!.menu = menu

        buildMenu()
        updateCommandClient()
    }

    private func destroyStatusItem() {
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
        menu = nil
        headerView = nil
        urlTestAllView = nil
        urlTestAllItem = nil
        servers.forget()
        currentGroups = []
        isURLTestingAll = false
        statusItemTitle = nil
        statusItemIsHighlighted = false
        statusItemTextModeSize = nil
        commandClient?.disconnect()
        commandClient = nil
    }

    private func buildMenu() {
        guard let menu else { return }
        menu.removeAllItems()

        headerView = StatusBarHeaderView(environments: environments)
        headerItem = NSMenuItem()
        headerItem!.view = headerView
        menu.addItem(headerItem!)

        groupsItem = NSMenuItem(title: NSLocalizedString("Servers", comment: ""), action: nil, keyEquivalent: "")
        groupsItem!.submenu = NSMenu()
        groupsItem!.isHidden = true
        menu.addItem(groupsItem!)

        profilesItem = NSMenuItem(title: NSLocalizedString("Key", comment: ""), action: nil, keyEquivalent: "")
        profilesItem!.submenu = NSMenu()
        menu.addItem(profilesItem!)

        menu.addItem(NSMenuItem.separator())

        let openItem = NSMenuItem(title: NSLocalizedString("Open", comment: ""), action: #selector(openApp), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let quitItem = NSMenuItem(title: NSLocalizedString("Quit", comment: ""), action: #selector(quitApp), keyEquivalent: "")
        quitItem.target = self
        menu.addItem(quitItem)

        // VPN4TV: the servers that came before there was a menu for them.
        updateGroupsMenu(environments.commandClient.groups)
        Task {
            await loadProfiles()
        }
    }

    private func observeProfile() {
        environments.$extensionProfile
            .receive(on: DispatchQueue.main)
            .sink { [weak self] profile in
                self?.headerView?.updateProfile(profile)
                self?.observeProfileStatus(profile)
                self?.updateCommandClient()
                self?.updateGroupsVisibility()
            }
            .store(in: &cancellables)

        environments.profileUpdate
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task {
                    await self?.loadProfiles()
                }
            }
            .store(in: &cancellables)

        environments.selectedProfileUpdate
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task {
                    await self?.loadProfiles()
                }
            }
            .store(in: &cancellables)

        environments.commandClient.$groups
            .receive(on: DispatchQueue.main)
            .sink { [weak self] groups in
                self?.updateGroupsMenu(groups)
            }
            .store(in: &cancellables)
    }

    private func observeProfileStatus(_ profile: ExtensionProfile?) {
        statusCancellable = nil
        guard let profile else { return }
        statusCancellable = profile.$status
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateCommandClient()
                self?.updateGroupsVisibility()
                self?.redrawStatusItem()
            }
    }

    private func updateGroupsVisibility() {
        let isConnected = environments.extensionProfile?.status.isConnected == true
        groupsItem?.isHidden = !isConnected
        if isConnected {
            environments.commandClient.connect()
        }
        updateURLTestAvailability()
    }

    private func loadProfiles() async {
        guard let submenu = profilesItem?.submenu else { return }
        submenu.removeAllItems()

        let profileList: [ProfilePreview]
        do {
            profileList = try await ProfileManager.list().map { ProfilePreview($0) }
        } catch {
            return
        }

        if profileList.isEmpty {
            let emptyItem = NSMenuItem(title: NSLocalizedString("No Keys", comment: ""), action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            submenu.addItem(emptyItem)
            return
        }

        var selectedProfileID = await SharedPreferences.selectedProfileID.get()
        if !profileList.contains(where: { $0.id == selectedProfileID }) {
            selectedProfileID = profileList[0].id
            await SharedPreferences.selectedProfileID.set(selectedProfileID)
        }

        for profile in profileList {
            let item = NSMenuItem(title: profile.name, action: #selector(selectProfile(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = profile.id
            item.state = profile.id == selectedProfileID ? .on : .off
            submenu.addItem(item)
        }
    }

    /// VPN4TV: the group Home switches between; the core's other groups and
    /// their tags say nothing to a person.
    private var serverGroup: LibboxOutboundGroup? {
        currentGroups.first { $0.type == "selector" && $0.selectable } ?? currentGroups.first(where: \.selectable)
    }

    private func updateGroupsMenu(_ groups: [LibboxOutboundGroup]?) {
        currentGroups = groups ?? []
        guard let submenu = groupsItem?.submenu else { return }
        defer { updateURLTestAvailability() }
        guard let group = serverGroup else {
            groupsItem?.isHidden = true
            return
        }
        groupsItem?.isHidden = environments.extensionProfile?.status.isConnected != true

        var tags: [String] = []
        var delays: [String: UInt16] = [:]
        let items = group.getItems()!
        while items.hasNext() {
            let server = items.next()!
            tags.append(server.tag)
            delays[server.tag] = UInt16(clamping: server.urlTestDelay)
        }
        if urlTestAllView == nil || !servers.update(tags: tags, delays: delays, selected: group.selected) {
            rebuildGroupsMenu(submenu)
            servers.build(in: submenu, tags: tags, delays: delays, selected: group.selected)
        }
    }

    /// What stands above the servers.
    private func rebuildGroupsMenu(_ submenu: NSMenu) {
        submenu.removeAllItems()

        let urlTestAllView = StatusBarURLTestView(title: NSLocalizedString("Test Latency", comment: "")) { [weak self] in
            self?.performURLTestForAllGroups()
        }
        let urlTestAllItem = NSMenuItem()
        urlTestAllItem.view = urlTestAllView
        self.urlTestAllView = urlTestAllView
        self.urlTestAllItem = urlTestAllItem
        submenu.addItem(urlTestAllItem)

        let closeAllItem = NSMenuItem(
            title: NSLocalizedString("Close All Connections", comment: ""),
            action: #selector(closeAllConnections),
            keyEquivalent: ""
        )
        closeAllItem.target = self
        submenu.addItem(closeAllItem)

        submenu.addItem(NSMenuItem.separator())
    }

    @objc private func selectProfile(_ sender: NSMenuItem) {
        guard let profileID = sender.representedObject as? Int64 else { return }
        Task {
            await SharedPreferences.selectedProfileID.set(profileID)
            environments.selectedProfileUpdate.send()
            if environments.extensionProfile?.status.isConnected == true {
                do {
                    try await environments.extensionProfile?.reloadService()
                } catch {
                    showAlert(String(localized: "Couldn't Apply the Change to the VPN"), error: error)
                }
            }
            await loadProfiles()
        }
    }

    private func selectServer(_ tag: String) {
        guard let group = serverGroup else { return }
        let groupTag = group.tag
        // VPN4TV: the one in force already; a real switch also closes the open connections.
        let previous: String? = group.selected == tag ? tag : nil

        Task {
            do {
                try CommandTarget.selectServer(LibboxNewStandaloneCommandClient()!, group: groupTag, tag: tag, previous: previous)
            } catch {
                showAlert(String(localized: "Couldn't Select the Server"), error: error)
            }
        }
    }

    @objc private func closeAllConnections() {
        do {
            try LibboxNewStandaloneCommandClient()!.closeConnections()
        } catch {
            showAlert(error: error)
        }
    }

    @objc private func openApp() {
        NSApp.setActivationPolicy(.regular)
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" }) {
            window.makeKeyAndOrderFront(nil)
        }
        if let dockApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first {
            dockApp.activate()
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100)) {
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    private func updateCommandClient() {
        guard statusItem != nil else { return }
        let shouldConnect = speedMode != .disabled && environments.extensionProfile?.status.isConnectedStrict == true
        if shouldConnect {
            if commandClient == nil {
                commandClient = CommandClient(.status, localOnly: true)
                commandClient!.statusPublisher
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] status in
                        self?.updateSpeedDisplay(status: status)
                    }
                    .store(in: &cancellables)
            }
            commandClient!.connect()
        } else {
            commandClient?.disconnect()
            updateSpeedDisplay(status: nil)
        }
    }

    private func updateSpeedDisplay(status: LibboxStatusMessage?) {
        guard let statusItem, let button = statusItem.button else { return }
        let title: String
        if speedMode == .disabled || status == nil || !status!.trafficAvailable {
            title = ""
        } else if speedMode == .enabled {
            // VPN4TV: show cumulative session traffic, not speed — users read a
            // low/zero idle speed as a bug and flood support.
            title = "↑ \(VTFormatBytes(status!.uplinkTotal))\n↓ \(VTFormatBytes(status!.downlinkTotal))"
        } else {
            title = VTFormatBytes(status!.uplinkTotal + status!.downlinkTotal)
        }

        let shouldUseIconOnly = title.isEmpty
        if shouldUseIconOnly != isIconOnlyMode {
            isIconOnlyMode = shouldUseIconOnly
            if shouldUseIconOnly {
                statusItemTitle = nil
                statusItemTextModeSize = nil
                button.image = renderStatusItemIconOnlyImage(highlighted: statusItemIsHighlighted)
                statusItem.length = statusItemIconOnlyImageSize().width
            } else {
                statusItemTitle = title
                let image = renderStatusItemImage(
                    title: title,
                    highlighted: statusItemIsHighlighted,
                    unified: speedMode == .unified
                )
                button.image = image
                if let image {
                    statusItemTextModeSize = image.size
                    statusItem.length = max(image.size.width, NSStatusBar.system.thickness)
                }
            }
        } else if !shouldUseIconOnly {
            if title != statusItemTitle {
                statusItemTitle = title
                button.image = renderStatusItemImage(
                    title: title,
                    highlighted: statusItemIsHighlighted,
                    unified: speedMode == .unified
                )
            }
        }
    }

    private func setStatusItemHighlighted(_ highlighted: Bool) {
        guard statusItemIsHighlighted != highlighted else { return }
        statusItemIsHighlighted = highlighted
        redrawStatusItem()
    }

    private func redrawStatusItem() {
        guard let button = statusItem?.button else { return }
        button.toolTip = "VPN4TV — " + (isOn ? String(localized: "Connected") : String(localized: "Disconnected"))
        if isIconOnlyMode {
            button.image = renderStatusItemIconOnlyImage(highlighted: statusItemIsHighlighted)
            return
        }
        guard let title = statusItemTitle else { return }
        button.image = renderStatusItemImage(
            title: title,
            highlighted: statusItemIsHighlighted,
            unified: speedMode == .unified
        )
    }

    private var isOn: Bool {
        environments.extensionProfile?.status.isConnectedStrict == true
    }

    /// VPN4TV: the icon is pale while the VPN is off, as those of the system
    /// are (Wi-Fi, Bluetooth): a glance is enough to know.
    private var iconStrength: CGFloat {
        isOn ? 1 : 0.4
    }

    private func renderStatusItemIconOnlyImage(highlighted: Bool) -> NSImage? {
        guard let icon = menuIcon else { return nil }
        let size = statusItemIconOnlyImageSize()
        let iconSize = statusItemIconSize(forHeight: size.height)
        guard iconSize.width > 0, iconSize.height > 0 else { return nil }
        let iconColor = highlighted ? NSColor.unemphasizedSelectedTextColor : NSColor.labelColor
        let strength = iconStrength

        let image = NSImage(size: size, flipped: false) { _ in
            let iconRect = NSRect(
                x: (size.width - iconSize.width) / 2,
                y: (size.height - iconSize.height) / 2,
                width: iconSize.width,
                height: iconSize.height
            )
            NSGraphicsContext.saveGraphicsState()
            iconColor.setFill()
            iconRect.fill()
            icon.draw(
                in: iconRect,
                from: .zero,
                operation: .destinationIn,
                fraction: strength,
                respectFlipped: true,
                hints: nil
            )
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
        image.isTemplate = false
        return image
    }

    private func renderStatusItemImage(title: String, highlighted: Bool, unified: Bool) -> NSImage? {
        let size = statusItemTextModeSize ?? statusItemImageSize()
        let textColor = highlighted ? NSColor.unemphasizedSelectedTextColor : NSColor.labelColor
        let iconColor = textColor
        let strength = iconStrength
        let icon = menuIcon
        let iconSize = statusItemIconSize(forHeight: size.height)
        let lineHeight = unified ? StatusItemLayout.unifiedLineHeight : StatusItemLayout.lineHeight
        let fontSize = unified ? StatusItemLayout.unifiedFontSize : StatusItemLayout.fontSize
        let textX = StatusItemLayout.horizontalPadding + iconSize.width + (iconSize.width > 0 ? StatusItemLayout.spacing : 0)

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.maximumLineHeight = lineHeight
        paragraphStyle.minimumLineHeight = lineHeight
        paragraphStyle.alignment = .right
        paragraphStyle.lineBreakMode = .byClipping

        let attributes: [NSAttributedString.Key: Any] = [
            .paragraphStyle: paragraphStyle,
            .font: NSFont.systemFont(ofSize: fontSize),
            .foregroundColor: textColor,
        ]
        let attributedTitle = NSAttributedString(string: title, attributes: attributes)
        let textRect: NSRect
        if unified {
            textRect = NSRect(x: textX, y: 0, width: StatusItemLayout.textWidth, height: size.height)
        } else {
            let textBounds = attributedTitle.boundingRect(
                with: NSSize(width: StatusItemLayout.textWidth, height: size.height),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            )
            let textHeight = min(ceil(textBounds.height), size.height)
            let textY = (size.height - textHeight) / 2
            textRect = NSRect(x: textX, y: textY, width: StatusItemLayout.textWidth, height: textHeight)
        }

        let image = NSImage(size: size, flipped: false) { _ in
            if let icon, iconSize.width > 0 {
                let iconY = (size.height - iconSize.height) / 2
                let iconRect = NSRect(
                    x: StatusItemLayout.horizontalPadding,
                    y: iconY,
                    width: iconSize.width,
                    height: iconSize.height
                )
                NSGraphicsContext.saveGraphicsState()
                iconColor.setFill()
                iconRect.fill()
                icon.draw(
                    in: iconRect,
                    from: .zero,
                    operation: .destinationIn,
                    fraction: strength,
                    respectFlipped: true,
                    hints: nil
                )
                NSGraphicsContext.restoreGraphicsState()
            }

            if unified, let context = NSGraphicsContext.current?.cgContext {
                let line = CTLineCreateWithAttributedString(attributedTitle)
                var ascent: CGFloat = 0
                var descent: CGFloat = 0
                var leading: CGFloat = 0
                CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
                let textHeight = ascent + descent
                let baselineY = (size.height - textHeight) / 2 + descent
                context.saveGState()
                context.textPosition = CGPoint(x: textRect.minX, y: baselineY)
                CTLineDraw(line, context)
                context.restoreGState()
            } else {
                attributedTitle.draw(
                    with: textRect,
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                    context: nil
                )
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    private func statusItemImageSize() -> NSSize {
        let height = NSStatusBar.system.thickness
        let iconSize = statusItemIconSize(forHeight: height)
        let spacing = iconSize.width > 0 ? StatusItemLayout.spacing : 0
        let width = StatusItemLayout.horizontalPadding * 2 + iconSize.width + spacing + StatusItemLayout.textWidth
        let size = NSSize(width: ceil(width), height: ceil(height))
        statusItemTextModeSize = size
        return size
    }

    private func statusItemIconOnlyImageSize() -> NSSize {
        let height = NSStatusBar.system.thickness
        let iconSize = statusItemIconSize(forHeight: height)
        let width = max(ceil(iconSize.width), NSStatusBar.system.thickness)
        return NSSize(width: width, height: ceil(height))
    }

    private func statusItemIconSize(forHeight height: CGFloat) -> NSSize {
        guard let menuIcon else { return .zero }
        let maxIconHeight = height - StatusItemLayout.verticalPadding * 2
        guard maxIconHeight > 0 else { return .zero }
        let scale = min(1, maxIconHeight / menuIcon.size.height)
        return NSSize(width: menuIcon.size.width * scale, height: menuIcon.size.height * scale)
    }

    #if DEBUG
        /// VPN4TV: for WindowSnapshot: a menu cannot be had without opening it
        /// on somebody's screen, so its lines are written out, and the icon as
        /// it is drawn now.
        static weak var shown: StatusBarController?

        func describe(to file: String) {
            func write(_ menu: NSMenu, _ indent: String) {
                for item in menu.items where !item.isHidden {
                    let title = item.view != nil ? "(\(type(of: item.view!)))" : item.isSeparatorItem ? "—" : item.attributedTitle?.string ?? item.title
                    print("VPN4TV-MENU: \(indent)\(item.state == .on ? "✓ " : "")\(title.replacingOccurrences(of: "\t", with: " | "))")
                    if let submenu = item.submenu { write(submenu, indent + "    ") }
                }
            }
            if let menu { write(menu, "") }
            // The pictures have no core: servers made up.
            let sample = NSMenu()
            rebuildGroupsMenu(sample)
            servers.build(in: sample, tags: ["auto", "NL2", "DE11H", "DE2", "US1", "Server X", "NL1"], delays: ["auto": 54, "DE11H": 54, "DE2": 61, "NL2": 48, "US1": 130], selected: "DE2")
            write(sample, "> ")
            guard let image = statusItem?.button?.image, let data = image.tiffRepresentation else { return }
            try? NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
        }
    #endif

    /// VPN4TV: titled with what failed where the app's alerts have a title
    /// for it (AlertState.localizedFailure), else «Ошибка».
    private func showAlert(_ title: String = NSLocalizedString("Error", comment: ""), error: Error) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.addButton(withTitle: NSLocalizedString("OK", comment: ""))
        alert.runModal()
    }

    private func updateURLTestAvailability() {
        let isConnected = environments.extensionProfile?.status.isConnected == true
        let hasGroups = currentGroups.contains(where: \.selectable)
        let allEnabled = isConnected && hasGroups && !isURLTestingAll
        urlTestAllView?.setLoading(isURLTestingAll)
        urlTestAllView?.setEnabled(allEnabled)
        urlTestAllItem?.isHidden = !isConnected || !hasGroups
    }

    private func performURLTestForAllGroups() {
        let groups = currentGroups.filter(\.selectable)
        guard !groups.isEmpty else { return }
        guard environments.extensionProfile?.status.isConnected == true else { return }
        guard !isURLTestingAll else { return }
        setURLTestAllRunning(true)

        Task {
            do {
                let client = LibboxNewStandaloneCommandClient()!
                for group in groups {
                    try await client.urlTest(group.tag)
                }
            } catch {
                await showAlert(String(localized: "Couldn't Test the Servers"), error: error)
            }
            await MainActor.run {
                self.setURLTestAllRunning(false)
            }
        }
    }

    private func setURLTestAllRunning(_ running: Bool) {
        isURLTestingAll = running
        updateURLTestAvailability()
    }

    // MARK: - NSMenuDelegate

    public func menuWillOpen(_: NSMenu) {
        headerView?.refresh()
        setStatusItemHighlighted(true)
        Task {
            await loadProfiles()
        }
    }

    public func menuDidClose(_: NSMenu) {
        setStatusItemHighlighted(false)
    }
}

// MARK: - StatusBarURLTestView

@MainActor
private class StatusBarURLTestView: NSView {
    private let titleLabel: NSTextField
    private let progressIndicator: NSProgressIndicator
    private let action: () -> Void
    private var isEnabled = true
    private var isLoading = false
    private var isHighlighted = false
    private var trackingArea: NSTrackingArea?

    init(title: String, action: @escaping () -> Void) {
        self.action = action
        titleLabel = NSTextField(labelWithString: title)
        progressIndicator = NSProgressIndicator()
        super.init(frame: NSRect(x: 0, y: 0, width: 250, height: 22))
        setupView()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupView() {
        titleLabel.font = NSFont.menuFont(ofSize: 0)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        progressIndicator.style = .spinning
        progressIndicator.controlSize = .small
        progressIndicator.isDisplayedWhenStopped = false
        progressIndicator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(progressIndicator)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: progressIndicator.leadingAnchor, constant: -8),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            progressIndicator.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            progressIndicator.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        updateState()
    }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        updateState()
    }

    func setLoading(_ loading: Bool) {
        isLoading = loading
        updateState()
    }

    private func updateState() {
        let canInteract = isEnabled && !isLoading
        if !canInteract {
            isHighlighted = false
        }
        if isHighlighted, canInteract {
            titleLabel.textColor = NSColor.selectedMenuItemTextColor
        } else {
            titleLabel.textColor = canInteract ? NSColor.labelColor : NSColor.disabledControlTextColor
        }
        if isLoading {
            progressIndicator.startAnimation(nil)
        } else {
            progressIndicator.stopAnimation(nil)
        }
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard isEnabled, !isLoading else { return }
        isHighlighted = true
        titleLabel.textColor = NSColor.selectedMenuItemTextColor
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        guard isEnabled, !isLoading else { return }
        isHighlighted = false
        titleLabel.textColor = NSColor.labelColor
        needsDisplay = true
    }

    override func mouseDown(with _: NSEvent) {
        guard isEnabled, !isLoading else { return }
        isHighlighted = true
        titleLabel.textColor = NSColor.selectedMenuItemTextColor
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard isEnabled, !isLoading else { return }
        let point = convert(event.locationInWindow, from: nil)
        if bounds.contains(point) {
            action()
        }
        isHighlighted = false
        titleLabel.textColor = NSColor.labelColor
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHighlighted {
            NSColor.selectedMenuItemColor.setFill()
            dirtyRect.fill()
        } else {
            NSColor.clear.setFill()
            dirtyRect.fill()
        }
        super.draw(dirtyRect)
    }
}

// MARK: - StatusBarHeaderView

@MainActor
private class StatusBarHeaderView: NSView {
    private let environments: ExtensionEnvironments
    private let titleLabel: NSTextField
    private let statusSwitch: NSSwitch
    private let loadingIndicator: NSProgressIndicator
    private var cancellables = Set<AnyCancellable>()

    init(environments: ExtensionEnvironments) {
        self.environments = environments

        titleLabel = NSTextField(labelWithString: Variant.applicationName)
        statusSwitch = NSSwitch()
        loadingIndicator = NSProgressIndicator()

        super.init(frame: NSRect(x: 0, y: 0, width: 250, height: 36))
        setupView()
        refresh()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupView() {
        titleLabel.font = .boldSystemFont(ofSize: 13)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        statusSwitch.target = self
        statusSwitch.action = #selector(statusSwitchChanged)
        statusSwitch.translatesAutoresizingMaskIntoConstraints = false
        addSubview(statusSwitch)

        loadingIndicator.style = .spinning
        loadingIndicator.controlSize = .small
        loadingIndicator.translatesAutoresizingMaskIntoConstraints = false
        loadingIndicator.startAnimation(nil)
        addSubview(loadingIndicator)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            statusSwitch.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            statusSwitch.centerYAnchor.constraint(equalTo: centerYAnchor),

            loadingIndicator.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            loadingIndicator.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    func refresh() {
        Task {
            if environments.extensionProfile == nil {
                await environments.reload()
            }
            updateProfile(environments.extensionProfile)
        }
    }

    func updateProfile(_ profile: ExtensionProfile?) {
        loadingIndicator.isHidden = profile != nil
        statusSwitch.isHidden = profile == nil

        if let profile {
            statusSwitch.isEnabled = profile.status.isEnabled
            statusSwitch.state = profile.status.isConnected ? .on : .off
            observeProfileStatus(profile)
        }
    }

    private func observeProfileStatus(_ profile: ExtensionProfile) {
        cancellables.removeAll()
        profile.$status
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                self?.statusSwitch.isEnabled = status.isEnabled
                self?.statusSwitch.state = status.isConnected ? .on : .off
            }
            .store(in: &cancellables)
    }

    @objc private func statusSwitchChanged() {
        let isOn = statusSwitch.state == .on
        Task {
            do {
                if isOn {
                    try await environments.extensionProfile?.start()
                } else {
                    try await environments.extensionProfile?.stop()
                }
            } catch {
                statusSwitch.state = isOn ? .off : .on
                let alert = NSAlert()
                // VPN4TV: as Home's Connect and Disconnect title their errors.
                alert.messageText = isOn ? String(localized: "Couldn't Connect") : String(localized: "Couldn't Disconnect")
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .warning
                alert.addButton(withTitle: NSLocalizedString("OK", comment: ""))
                alert.runModal()
            }
        }
    }
}

// MARK: - NSColor Extension

extension NSColor {
    static func delayColor(for delay: UInt16) -> NSColor {
        switch delay {
        case 0:
            return .systemGray
        case ..<800:
            return .systemGreen
        case 800 ..< 1500:
            return .systemYellow
        default:
            return .systemOrange
        }
    }
}
