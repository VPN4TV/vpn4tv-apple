import Foundation
import Libbox
import os

// VPN4TV: Swift port of the Android bridge wrappers (com.vpn4tv.app.{xray,
// outline,wireproxy}.*Bridge). The xray-core / outline-sdk / amneziawg
// runtimes are compiled INTO our libbox and exported to Apple, so these just
// drive the embedded instances via LibboxStart*/Stop*. They MUST run inside the
// NE extension process (ExtensionProvider), where libbox lives, started before
// the sing-box service and stopped after it. sing-box reaches them over loopback
// SOCKS (127.0.0.1:<port>, see BridgePorts).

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

/// Brings the bridges in line with the sidecar JSONs the app passes in the NE
/// start options. sync() runs before the sing-box service starts, on start and on
/// every reload: a bridge whose config did not change keeps running (a restart
/// costs olcRTC a fresh 10–60 s session, and the core leaves app-started bridges
/// alone on reload since 872eb064), one the profile no longer has is stopped, and
/// a changed one is restarted, like BoxService.syncBridges on Android. Each
/// bridge gets the BridgeAuth pair (and Outline/AmneziaWG the BridgeDns servers)
/// in memory only. A start failure tears down
/// every bridge and rethrows. stopAll() runs after the service stops.
enum BridgeOrchestrator {
    static let optionXray = "vpn4tvXrayConfig"
    static let optionOutline = "vpn4tvOutlineConfig"
    static let optionWireproxy = "vpn4tvWireproxyConfig"
    static let optionOlcrtc = "vpn4tvOlcrtcConfig"

    private enum Kind: CaseIterable { case xray, outline, wireproxy, olcrtc }

    private static let lock = NSLock()
    /// The config each running bridge was started from, as the app passed it:
    /// before the credentials and before Outline dynamic keys are resolved.
    private static var running: [Kind: String] = [:]

    static func sync(xray: String?, outline: String?, wireproxy: String?, olcrtc: String?) async throws {
        let wanted = ([.xray: xray, .outline: outline, .wireproxy: wireproxy, .olcrtc: olcrtc] as [Kind: String?])
            .compactMapValues { config in config.flatMap { $0.isEmpty ? nil : $0 } }
        // Outline dynamic keys (ssconf://) are fetched when the bridge starts
        // rather than at import: the provider rotates servers behind them, so a
        // key resolved once goes stale. Falls back to the last key that worked
        // when the host is blocked. Only for a changed config: a reload that
        // keeps the bridge running costs no fetch.
        var resolvedOutline: String?
        if let outline = wanted[.outline], outline != runningConfig(.outline) {
            resolvedOutline = await OutlineDynamicKeys.resolve(outline)
        }
        try apply(wanted, resolvedOutline: resolvedOutline)
    }

    static func stopAll() {
        lock.lock(); defer { lock.unlock() }
        stopAllLocked()
    }

    private static func runningConfig(_ kind: Kind) -> String? {
        lock.lock(); defer { lock.unlock() }
        return running[kind]
    }

    private static func apply(_ wanted: [Kind: String], resolvedOutline: String?) throws {
        lock.lock(); defer { lock.unlock() }
        for kind in Kind.allCases where wanted[kind] != running[kind] {
            guard let config = wanted[kind] else {
                stop(kind)
                running[kind] = nil
                continue
            }
            do {
                // Not recorded when it did not start, so the next sync tries again.
                running[kind] = try start(kind, config, resolvedOutline: resolvedOutline) ? config : nil
            } catch {
                stopAllLocked()
                throw error
            }
        }
    }

    /// A start replaces a running bridge of the same kind. False when there was
    /// nothing to start: an Outline sidecar whose every key is still unknown (see
    /// OutlineDynamicKeys.dropUnresolved). The old bridge of that kind is stopped
    /// then, and the tunnel goes on without it.
    private static func start(_ kind: Kind, _ config: String, resolvedOutline: String?) throws -> Bool {
        switch kind {
        case .xray: try XrayBridge.start(BridgeAuth.applyToXray(config))
        case .outline:
            guard let usable = OutlineDynamicKeys.dropUnresolved(resolvedOutline ?? config) else {
                OutlineBridge.stop()
                return false
            }
            try OutlineBridge.start(BridgeDns.applyToEndpoints(BridgeAuth.applyToEndpoints(usable)))
        case .wireproxy: try WireproxyBridge.start(BridgeDns.applyToEndpoints(BridgeAuth.applyToEndpoints(config)))
        case .olcrtc: try OlcrtcBridge.start(BridgeAuth.applyToEndpoints(config))
        }
        return true
    }

    private static func stop(_ kind: Kind) {
        switch kind {
        case .xray: XrayBridge.stop()
        case .outline: OutlineBridge.stop()
        case .wireproxy: WireproxyBridge.stop()
        case .olcrtc: OlcrtcBridge.stop()
        }
    }

    private static func stopAllLocked() {
        for kind in Kind.allCases { stop(kind) }
        running.removeAll()
    }
}
