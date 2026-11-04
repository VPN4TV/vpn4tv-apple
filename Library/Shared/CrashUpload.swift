import Foundation

// VPN4TV: best-effort off-device upload of diagnostic dumps to bell.a4e.ar/crash
// (Swift port of the Android CrashUpload). Used by the connect watchdog
// (kind="hang", a Go goroutine dump) and native crash surfacing (kind="crash").
// Off the calling path, never throws.
public enum CrashUpload {
    /// VPN4TV: `phase` goes in X-Phase: where a start or reload hung
    /// (LifecycleWatchdog). `completion` runs once the request has ended, or
    /// at once when there is nothing to send.
    public static func upload(_ content: String, kind: String, phase: String? = nil, completion: (@Sendable () -> Void)? = nil) {
        guard !content.isEmpty, let url = URL(string: "https://bell.a4e.ar/crash") else {
            completion?()
            return
        }
        let capped = content.count > 1_500_000 ? String(content.prefix(1_500_000)) : content
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.setValue(kind, forHTTPHeaderField: "X-Kind")
        req.setValue(Bundle.main.version, forHTTPHeaderField: "X-VC")
        req.setValue(deviceString(), forHTTPHeaderField: "X-Device")
        req.setValue(osString(), forHTTPHeaderField: "X-OS")
        if let phase { req.setValue(phase, forHTTPHeaderField: "X-Phase") }
        req.httpBody = Data(capped.utf8)
        // VPN4TV: a completion handler, not a Swift task: a hang report goes
        // out while the Swift concurrency pool may be what is stuck.
        URLSession.shared.dataTask(with: req) { _, _, _ in completion?() }.resume()
    }

    private static func deviceString() -> String {
        #if os(macOS)
            return "mac"
        #else
            return "ios/tvos"
        #endif
    }

    private static func osString() -> String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }
}
