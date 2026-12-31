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
/// in memory only. A start failure stops only that bridge; the VPN goes on
/// without it while the profile has other servers (BridgeServers), otherwise it
/// is rethrown: the others keep running, the unchanged ones the running service
/// still routes to among them. A failed reload goes back to the old configs, a failed start
/// stops them all (ExtensionProvider). stopAll() runs after the service stops.
enum BridgeOrchestrator {
    static let optionXray = "vpn4tvXrayConfig"
    static let optionOutline = "vpn4tvOutlineConfig"
    static let optionWireproxy = "vpn4tvWireproxyConfig"
    static let optionOlcrtc = "vpn4tvOlcrtcConfig"
    static let optionTrustTunnel = "vpn4tvTrustTunnelConfig"

    private enum Kind: CaseIterable { case xray, outline, wireproxy, olcrtc, trusttunnel }

    private static let lock = NSLock()
    /// The config each running bridge was started from, as the app passed it:
    /// before the credentials and before Outline dynamic keys are resolved.
    private static var running: [Kind: String] = [:]
    /// VPN4TV: bumped by stopAll(). A sync that was waiting on an Outline key
    /// while the tunnel stopped starts nothing afterwards.
    private static var generation = 0
    /// VPN4TV: what became of the Outline dynamic keys the running bridge was
    /// started with (the last fetch; a reload that keeps the bridge fetches
    /// nothing and keeps these). Empty without dynamic keys.
    private static var outlineKeys: [OutlineDynamicKeys.Outcome] = []
    /// VPN4TV: the sidecar the running Outline bridge was started from, its
    /// dynamic keys filled in (before the credentials and this install's ports).
    private static var outlineResolved: String?

    /// VPN4TV: the core's tags of the TrustTunnel servers by the port of their
    /// bridge endpoint on this install, of the config the bridges were last
    /// brought in line with. Under a lock of its own: the library reads it on
    /// its thread, and `lock` may be held then by a stop waiting for that thread.
    private static let tagsLock = NSLock()
    private static var trustTunnelTags: [Int: String] = [:]

    /// VPN4TV: a TrustTunnel server is probed again as soon as its client has
    /// connected (ConnectedProbes).
    private static let probeQueue = DispatchQueue(label: "vpn4tv.connected-probes", qos: .utility)
    private static let connectedProbes = ConnectedProbes(
        schedule: { delay, action in probeQueue.asyncAfter(deadline: .now() + delay, execute: action) },
        probe: askDelayProbe
    )
    private static let probeLogger = Logger(category: "TrustTunnel")

    /// VPN4TV: the bridges the last sync went on without (BridgeServers), a line for each.
    private static var leftOutLines: [String] = []
    static var leftOut: [String] {
        lock.lock(); defer { lock.unlock() }
        return leftOutLines
    }

    static var outlineOutcomes: [OutlineDynamicKeys.Outcome] {
        lock.lock(); defer { lock.unlock() }
        return outlineKeys
    }

    /// VPN4TV: `phase` hears which step runs, for the start watchdog's report.
    /// `servers` is the profile's sing-box config, its outbounds on the
    /// sidecars' own ports: where the TrustTunnel servers' tags are read from.
    static func sync(
        xray: String?, outline: String?, wireproxy: String?, olcrtc: String?, trusttunnel: String? = nil,
        servers: String? = nil,
        phase: ((String) -> Void)? = nil
    ) async throws {
        let wanted = ([.xray: xray, .outline: outline, .wireproxy: wireproxy, .olcrtc: olcrtc, .trusttunnel: trusttunnel] as [Kind: String?])
            .compactMapValues { config in config.flatMap { $0.isEmpty ? nil : $0 } }
        // Of the profile now given, whether or not its TrustTunnel bridge is restarted below.
        setTrustTunnelTags(wanted[.trusttunnel] == nil ? [:] : trustTunnelTags(of: servers ?? ""))
        let generation = currentGeneration()
        // Outline dynamic keys (ssconf://) are fetched when the bridge starts
        // rather than at import: the provider rotates servers behind them, so a
        // key resolved once goes stale. Falls back to the last key that worked
        // when the host is blocked. Only for a changed config: a reload that
        // keeps the bridge running costs no fetch.
        var resolvedOutline: String?
        var outlineKeys: [OutlineDynamicKeys.Outcome]?
        if let outline = wanted[.outline], outline != runningConfig(.outline) {
            phase?("bridges:outline-key")
            let resolution = await OutlineDynamicKeys.resolve(outline)
            resolvedOutline = resolution.sidecar
            outlineKeys = resolution.outcomes
        } else if wanted[.outline] == nil {
            outlineKeys = []
        }
        phase?("bridges:start")
        // VPN4TV: the LibboxStart* calls block: on BlockingIO's queue, not on
        // the Swift concurrency pool.
        try await BlockingIO.run {
            try apply(wanted, resolvedOutline: resolvedOutline, outlineKeys: outlineKeys, servers: servers ?? "", generation: generation)
        }
    }

    static func stopAll() {
        lock.lock(); defer { lock.unlock() }
        generation += 1
        outlineKeys = []
        outlineResolved = nil
        stopAllLocked()
    }

    private static func currentGeneration() -> Int {
        lock.lock(); defer { lock.unlock() }
        return generation
    }

    private static func runningConfig(_ kind: Kind) -> String? {
        lock.lock(); defer { lock.unlock() }
        return running[kind]
    }

    private static func apply(
        _ wanted: [Kind: String], resolvedOutline: String?, outlineKeys: [OutlineDynamicKeys.Outcome]?, servers: String,
        generation: Int
    ) throws {
        lock.lock(); defer { lock.unlock() }
        var failed: [String] = []
        leftOutLines = []
        guard generation == self.generation else {
            throw NSError(domain: "BridgeOrchestrator", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "the bridges were stopped meanwhile",
            ])
        }
        if let outlineKeys {
            self.outlineKeys = outlineKeys
        }
        for kind in Kind.allCases where wanted[kind] != running[kind] {
            guard let config = wanted[kind] else {
                stop(kind)
                running[kind] = nil
                if kind == .outline { outlineResolved = nil }
                continue
            }
            do {
                // Not recorded when it did not start, so the next sync tries again.
                running[kind] = try start(kind, config, resolvedOutline: resolvedOutline) ? config : nil
                if kind == .outline { outlineResolved = running[kind] == nil ? nil : (resolvedOutline ?? config) }
            } catch {
                // VPN4TV: only this one is down (a start replaces the bridge of
                // its kind); the others stay as they are.
                running[kind] = nil
                if kind == .outline { outlineResolved = nil }
                // The profile has other servers: the VPN goes on with them.
                failed.append(config)
                guard BridgeServers.othersLeft(profile: servers, failed: failed) else { throw error }
                leftOutLines.append("the \(kind) bridge did not start, its servers are left out: \(error.localizedDescription)")
            }
        }
    }

    /// VPN4TV: what a fetch after the start made of the keys: its outcomes,
    /// whether they went to the running Outline bridge (`applied`: not when
    /// the bridges changed or stopped meanwhile), and why the bridge did not
    /// restart with the keys that came.
    struct OutlineAgain: Sendable {
        var outcomes: [OutlineDynamicKeys.Outcome] = []
        var applied = false
        var restartError: String?
    }

    /// VPN4TV: the Outline keys of `ports` that did not come before the start,
    /// fetched again through the core's `entry`. Keys that come go to the
    /// running Outline bridge, restarted with them, unless the bridges changed
    /// or stopped while they were fetched: then they are not for the bridges
    /// running now (they are in the cache for the next start all the same).
    /// As Android BoxService.fetchOutlineKeysAgain / restartOutline.
    @available(macOS 14.0, iOS 17.0, tvOS 17.0, *)
    static func fetchOutlineAgain(ports: Set<Int>, through entry: OutlineDynamicKeys.Entry) async -> OutlineAgain {
        let (raw, resolved, generation): (String?, String?, Int) = {
            lock.lock(); defer { lock.unlock() }
            return (running[.outline], outlineResolved, self.generation)
        }()
        guard let raw, let resolved else { return OutlineAgain() }
        let resolution = await OutlineDynamicKeys.resolveAgain(resolved, onlyPorts: ports, through: entry)
        var again = OutlineAgain(outcomes: resolution.outcomes)
        do {
            again.applied = try await BlockingIO.run {
                try restartOutline(raw: raw, from: resolved, to: resolution.sidecar, outcomes: resolution.outcomes, generation: generation)
            }
        } catch {
            again.restartError = error.localizedDescription
        }
        return again
    }

    /// False when the bridges changed or stopped since the fetch began. The
    /// bridge restarts only when a key differs from the one it runs with.
    private static func restartOutline(
        raw: String, from resolved: String, to updated: String, outcomes: [OutlineDynamicKeys.Outcome], generation: Int
    ) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard generation == self.generation, running[.outline] == raw, outlineResolved == resolved else { return false }
        if updated != resolved {
            do {
                running[.outline] = try start(.outline, raw, resolvedOutline: updated) ? raw : nil
                outlineResolved = running[.outline] == nil ? nil : updated
            } catch {
                // A failed start leaves no Outline bridge: its servers are refused,
                // as before the fetch, until the next start or reload.
                running[.outline] = nil
                outlineResolved = nil
                throw error
            }
        }
        outlineKeys = OutlineDynamicKeys.merged(outlineKeys, with: outcomes)
        return true
    }

    /// A start replaces a running bridge of the same kind. False when there was
    /// nothing to start: an Outline sidecar whose every key is still unknown (see
    /// OutlineDynamicKeys.dropUnresolved). The old bridge of that kind is stopped
    /// then, and the tunnel goes on without it.
    /// VPN4TV: each on this install's ports (BridgePortBase), as the sing-box
    /// outbounds that reach them (ExtensionProvider.startService).
    private static func start(_ kind: Kind, _ config: String, resolvedOutline: String?) throws -> Bool {
        switch kind {
        case .xray: try XrayBridge.start(BridgePortBase.applyToXray(BridgeAuth.applyToXray(config)))
        case .outline:
            guard let usable = OutlineDynamicKeys.dropUnresolved(resolvedOutline ?? config) else {
                OutlineBridge.stop()
                return false
            }
            try OutlineBridge.start(BridgePortBase.applyToEndpoints(BridgeDns.applyToEndpoints(BridgeAuth.applyToEndpoints(usable))))
        case .wireproxy: try WireproxyBridge.start(BridgePortBase.applyToEndpoints(BridgeDns.applyToEndpoints(BridgeAuth.applyToEndpoints(config))))
        case .olcrtc: try OlcrtcBridge.start(BridgePortBase.applyToEndpoints(BridgeAuth.applyToEndpoints(config)))
        case .trusttunnel:
            connectedProbes.reset()
            // The core may have asked a server before its client was connected,
            // and was refused: see ConnectedProbes.
            try TrustTunnelBridge.start(BridgePortBase.applyToEndpoints(BridgeAuth.applyToEndpoints(config))) { port in
                if let tag = trustTunnelTag(port) { connectedProbes.connected(tag) }
            }
        }
        return true
    }

    /// The tags of a config's outbounds to the bridges, by the port each has on
    /// this install (`map`: BridgePortBase's, which the library's ports went through).
    static func trustTunnelTags(of config: String, map: (Int) -> Int = BridgePortBase.map) -> [Int: String] {
        var tags: [Int: String] = [:]
        for (port, tag) in ConnectedProbes.tagsByPort(config, host: BridgePorts.socksHost) {
            tags[map(port)] = tag
        }
        return tags
    }

    private static func setTrustTunnelTags(_ tags: [Int: String]) {
        tagsLock.lock(); defer { tagsLock.unlock() }
        trustTunnelTags = tags
    }

    private static func trustTunnelTag(_ port: Int) -> String? {
        tagsLock.lock(); defer { tagsLock.unlock() }
        return trustTunnelTags[port]
    }

    /// Asks the core to probe the server `tag` alone, as the Servers screen does
    /// for a group. False when the core did not take the request: it has not
    /// started yet or is reloading.
    private static func askDelayProbe(_ tag: String) -> Bool {
        guard let client = LibboxNewStandaloneCommandClient() else { return false }
        defer { try? client.disconnect() }
        do {
            try client.urlTest(tag)
        } catch {
            return false
        }
        probeLogger.info("a server's client has connected, the core probes its delay again")
        return true
    }

    private static func stop(_ kind: Kind) {
        switch kind {
        case .xray: XrayBridge.stop()
        case .outline: OutlineBridge.stop()
        case .wireproxy: WireproxyBridge.stop()
        case .olcrtc: OlcrtcBridge.stop()
        case .trusttunnel:
            connectedProbes.reset()
            TrustTunnelBridge.stop()
        }
    }

    private static func stopAllLocked() {
        for kind in Kind.allCases { stop(kind) }
        running.removeAll()
        outlineResolved = nil
    }
}
