import Foundation

// VPN4TV: best-effort off-device upload of diagnostic dumps to bell.a4e.ar/crash
// (Swift port of the Android CrashUpload). Used by the connect watchdog
// (kind="hang", a Go goroutine dump) and native crash surfacing (kind="crash").
// Off the calling path, never throws.
public enum CrashUpload {
    public static func upload(_ content: String, kind: String) {
        guard !content.isEmpty else { return }
        let capped = content.count > 1_500_000 ? String(content.prefix(1_500_000)) : content
        Task.detached(priority: .utility) {
            guard let url = URL(string: "https://bell.a4e.ar/crash") else { return }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 10
            req.setValue(kind, forHTTPHeaderField: "X-Kind")
            req.setValue(Bundle.main.version, forHTTPHeaderField: "X-VC")
            req.setValue(deviceString(), forHTTPHeaderField: "X-Device")
            req.setValue(osString(), forHTTPHeaderField: "X-OS")
            req.httpBody = Data(capped.utf8)
            _ = try? await URLSession.shared.data(for: req)
        }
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
