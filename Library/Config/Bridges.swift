import Foundation
import Libbox
import os

// VPN4TV: Swift port of the Android bridge wrappers (com.vpn4tv.app.{xray,
// outline,wireproxy}.*Bridge). The xray-core / outline-sdk / amneziawg
// runtimes are compiled INTO our libbox and exported to Apple, so these just
// drive the embedded instances via LibboxStart*/Stop*. They MUST run inside the
// NE extension process (ExtensionProvider), where libbox lives, started before
// the sing-box service and stopped after it. sing-box reaches them over loopback
// SOCKS (127.0.0.127:<port>, see BridgePorts).

enum XrayBridge {
    private static let logger = Logger(category: "XrayBridge")
    private static let lock = NSLock()
    private(set) static var running = false

    static func start(_ configJSON: String) throws {
        lock.lock(); defer { lock.unlock() }
        if running { stopLocked() }
        var error: NSError?
        LibboxStartXrayInstance(configJSON, &error)
        if let error { logger.error("start xray failed: \(error.localizedDescription)"); throw error }
        running = true
        logger.info("xray started")
    }

    static func stop() { lock.lock(); defer { lock.unlock() }; stopLocked() }

    private static func stopLocked() {
        guard running else { return }
        var error: NSError?
        LibboxStopXrayInstance(&error)
        if let error { logger.error("stop xray failed: \(error.localizedDescription)") }
        running = false
    }
}

enum OutlineBridge {
    private static let logger = Logger(category: "OutlineBridge")
    private static let lock = NSLock()
    private(set) static var running = false

    static func start(_ configJSON: String) throws {
        lock.lock(); defer { lock.unlock() }
        if running { stopLocked() }
        var error: NSError?
        LibboxStartOutlineBridge(configJSON, &error)
        if let error { logger.error("start outline failed: \(error.localizedDescription)"); throw error }
        running = true
        logger.info("outline bridge started")
    }

    static func stop() { lock.lock(); defer { lock.unlock() }; stopLocked() }

    private static func stopLocked() {
        guard running else { return }
        var error: NSError?
        LibboxStopOutlineBridge(&error)
        if let error { logger.error("stop outline failed: \(error.localizedDescription)") }
        running = false
    }
}

enum WireproxyBridge {
    private static let logger = Logger(category: "WireproxyBridge")
    private static let lock = NSLock()
    private(set) static var running = false

    static func start(_ configJSON: String) throws {
        lock.lock(); defer { lock.unlock() }
        if running { stopLocked() }
        var error: NSError?
        LibboxStartWireproxyBridge(configJSON, &error)
        if let error { logger.error("start wireproxy failed: \(error.localizedDescription)"); throw error }
        running = true
        logger.info("wireproxy bridge started")
    }

    static func stop() { lock.lock(); defer { lock.unlock() }; stopLocked() }

    private static func stopLocked() {
        guard running else { return }
        var error: NSError?
        LibboxStopWireproxyBridge(&error)
        if let error { logger.error("stop wireproxy failed: \(error.localizedDescription)") }
        running = false
    }
}

enum OlcrtcBridge {
    private static let logger = Logger(category: "OlcrtcBridge")
    private static let lock = NSLock()
    private(set) static var running = false

    static func start(_ configJSON: String) throws {
        lock.lock(); defer { lock.unlock() }
        if running { stopLocked() }
        var error: NSError?
        LibboxStartOlcrtcBridge(configJSON, &error)
        if let error { logger.error("start olcrtc failed: \(error.localizedDescription)"); throw error }
        running = true
        logger.info("olcrtc bridge started")
    }

    static func stop() { lock.lock(); defer { lock.unlock() }; stopLocked() }

    private static func stopLocked() {
        guard running else { return }
        var error: NSError?
        LibboxStopOlcrtcBridge(&error)
        if let error { logger.error("stop olcrtc failed: \(error.localizedDescription)") }
        running = false
    }
}

/// Starts/stops all bridges together, from the sidecar JSONs the app passes in
/// the NE start options. Call startAll before the sing-box service starts and
/// stopAll after it stops. A start failure tears down every bridge and rethrows.
enum BridgeOrchestrator {
    static let optionXray = "vpn4tvXrayConfig"
    static let optionOutline = "vpn4tvOutlineConfig"
    static let optionWireproxy = "vpn4tvWireproxyConfig"
    static let optionOlcrtc = "vpn4tvOlcrtcConfig"

    static func startAll(xray: String?, outline: String?, wireproxy: String?, olcrtc: String? = nil) throws {
        do {
            if let xray, !xray.isEmpty { try XrayBridge.start(xray) }
            if let outline, !outline.isEmpty { try OutlineBridge.start(outline) }
            if let wireproxy, !wireproxy.isEmpty { try WireproxyBridge.start(wireproxy) }
            if let olcrtc, !olcrtc.isEmpty { try OlcrtcBridge.start(olcrtc) }
        } catch {
            stopAll()
            throw error
        }
    }

    static func stopAll() {
        XrayBridge.stop()
        OutlineBridge.stop()
        WireproxyBridge.stop()
        OlcrtcBridge.stop()
    }
}
