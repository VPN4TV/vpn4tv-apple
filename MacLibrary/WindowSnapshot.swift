#if DEBUG
    import AppKit
    import Library

    /// VPN4TV: pictures of the Mac's windows without showing them to whoever is
    /// at the Mac. A debug build started with VPN4TV_SNAPSHOT=<file.png> in its
    /// environment stays out of the Dock and behind everything, keeps its
    /// windows past the edge of the screen, saves each one after some seconds
    /// (<file>.png, and <file>-sheet.png for a sheet over it) and quits.
    /// VPN4TV_SNAPSHOT_LOOK=dark, VPN4TV_SNAPSHOT_AFTER=<seconds>,
    /// VPN4TV_SNAPSHOT_HOME=<folder> for its data, VPN4TV_SNAPSHOT_SIZE=1200x750
    /// for the window. The windows are drawn as the active one's are. With
    /// VPN4TV_SNAPSHOT_GLASS=1 there are no pictures: the window stays in its place,
    /// unseen, for a test that presses its rows.
    @MainActor
    public enum WindowSnapshot {
        private nonisolated static let environment = ProcessInfo.processInfo.environment
        private nonisolated static let file = environment["VPN4TV_SNAPSHOT"]
        public nonisolated static var isOn: Bool { file != nil }

        private static let aside = NSPoint(x: -12000, y: 300)

        /// Before anything reads the app's data: a folder of its own instead of
        /// the group's, which belongs to the real app.
        public static func prepare() {
            guard isOn, let home = environment["VPN4TV_SNAPSHOT_HOME"] else { return }
            FilePath.sharedDirectory = URL(fileURLWithPath: home, isDirectory: true)
        }

        static func start() {
            guard let file else { return }
            NSApp.setActivationPolicy(.accessory)
            NSApp.appearance = NSAppearance(named: environment["VPN4TV_SNAPSHOT_LOOK"] == "dark" ? .darkAqua : .aqua)
            drawAsActive()
            let size = (environment["VPN4TV_SNAPSHOT_SIZE"] ?? "").split(separator: "x").compactMap { Double($0) }
            let end = Date(timeIntervalSinceNow: Double(environment["VPN4TV_SNAPSHOT_AFTER"] ?? "") ?? 4)
            if environment["VPN4TV_SNAPSHOT_GLASS"] != nil {
                // In its usual place, but of glass: nobody sees it or hits it with the
                // mouse, and the accessibility interface can press its rows.
                Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
                    MainActor.assumeIsolated {
                        for window in NSApp.windows where window.alphaValue > 0.02 && window.frame.width > 200 {
                            // Not quite nothing: what is not seen at all is not drawn either.
                            window.alphaValue = 0.01
                            window.ignoresMouseEvents = true
                            window.level = .floating
                            window.orderFrontRegardless()
                            if size.count == 2 { window.setContentSize(NSSize(width: size[0], height: size[1])) }
                        }
                        if Date() >= end { exit(0) }
                    }
                }
                // As when the person goes to another app and comes back.
                if let after = environment["VPN4TV_SNAPSHOT_FOCUS"].flatMap(Double.init) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + after) { attention(false) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + after + 2) { attention(true) }
                }
                return
            }
            Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { timer in
                MainActor.assumeIsolated {
                    for window in NSApp.windows where window.sheetParent == nil && window.frame.minX > -5000 {
                        window.setFrameOrigin(aside)
                        if size.count == 2, window.styleMask.contains(.resizable) {
                            window.setFrame(NSRect(origin: aside, size: NSSize(width: size[0], height: size[1])), display: true)
                        }
                        window.becomeKey()
                        window.becomeMain()
                    }
                    guard Date() >= end else { return }
                    timer.invalidate()
                    for window in NSApp.windows where window.isVisible && window.frame.width > 200 {
                        save(window, to: window.sheetParent == nil ? file : file.replacingOccurrences(of: ".png", with: "-sheet.png"))
                    }
                    StatusBarController.shown?.describe(to: file.replacingOccurrences(of: ".png", with: "-icon.png"))
                    exit(0)
                }
            }
        }

        private static func attention(_ comes: Bool) {
            for window in NSApp.windows where window.frame.width > 200 {
                if comes { window.becomeKey(); window.becomeMain() } else { window.resignMain(); window.resignKey() }
            }
            NotificationCenter.default.post(name: comes ? NSApplication.didBecomeActiveNotification : NSApplication.didResignActiveNotification, object: NSApp)
            print("VPN4TV-SNAPSHOT: attention \(comes)")
        }

        /// Coloured window buttons and a sidebar that is not greyed out, without
        /// taking the keyboard from whoever is at the Mac.
        private static func drawAsActive() {
            let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
            for name in ["isKeyWindow", "isMainWindow", "_hasActiveAppearance", "_hasActiveControls", "_hasKeyAppearance", "_hasMainAppearance", "hasKeyAppearance", "hasMainAppearance"] {
                guard let method = class_getInstanceMethod(NSWindow.self, NSSelectorFromString(name)) else { continue }
                method_setImplementation(method, imp_implementationWithBlock(yes))
            }
        }

        /// The window as the window server has it: title bar, sidebar and
        /// materials included. The call left the SDK for ScreenCaptureKit, which
        /// asks for leave to record the screen; for one's own windows it is
        /// still there without asking.
        private static func save(_ window: NSWindow, to file: String) {
            typealias Create = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return }
            let create = unsafeBitCast(symbol, to: Create.self)
            // Only this window (1 << 3), without its shadow (1 << 0), at the screen's own resolution (1 << 3).
            guard let image = create(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0 | 1 << 3)?.takeRetainedValue() else {
                print("VPN4TV-SNAPSHOT: no picture of «\(window.title)»")
                return
            }
            let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            try? data?.write(to: URL(fileURLWithPath: file))
            print("VPN4TV-SNAPSHOT: \(file) \(image.width)x\(image.height) «\(window.title)»")
        }
    }
#endif
