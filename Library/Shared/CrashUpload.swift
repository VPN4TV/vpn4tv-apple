import Foundation
import os

// VPN4TV: best-effort off-device upload of diagnostic reports to
// bell.a4e.ar/crash, the receiver of the Android client (CrashUpload.kt) and
// the desktop one (crashUpload.ts). Kinds: "crash" (a Go crash, with the
// native report when there is one), "crash-native", "oom", "exit-unclean" (the
// extension ended without a stop), "hang" (the watchdog's goroutine dump),
// "hang-native" (its native threads) and "user-report" (Send to support).
// ReportUploader builds the bodies and says what each one holds.
//
// The receiver keeps X-VC, X-Device and X-Bridges in the first line of the
// stored report, and the body. As on Android, X-VC is the build number and
// X-Bridges the bridges of the session; X-Device carries the client, the OS
// and the model ("apple-tvos 26.0.1 AppleTV14,1"). The other headers are for a
// receiver that reads them; the bodies repeat them (their vpn4tv.json part).
// Off the calling path, never throws.
public enum CrashUpload {
    private static let logger = Logger(category: "CrashUpload")
    public static let receiver = URL(string: "https://bell.a4e.ar/crash")!
    /// The receiver takes 2 MB; the rest of the body is cut.
    static let maxBody = 1_500_000

    /// Desktop sends "desktop-<platform>-<arch>".
    public static var client: String {
        #if os(iOS)
            return "apple-ios"
        #elseif os(tvOS)
            return "apple-tvos"
        #else
            return "apple-macos"
        #endif
    }

    public static let osVersion: String = {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return v.patchVersion == 0 ? "\(v.majorVersion).\(v.minorVersion)" : "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }()

    /// The hardware model: iPhone17,5, AppleTV14,1, Mac16,1.
    public static let model: String = {
        #if os(macOS)
            var size = 0
            sysctlbyname("hw.model", nil, &size, nil, 0)
            var buffer = [CChar](repeating: 0, count: max(size, 1))
            sysctlbyname("hw.model", &buffer, &size, nil, 0)
            let name = String(cString: buffer)
        #else
            var info = utsname()
            uname(&info)
            let name = withUnsafeBytes(of: &info.machine) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
        #endif
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return simulated + " (simulator)"
        }
        return name.isEmpty ? "unknown" : name
    }()

    /// X-Device: Android sends "<manufacturer> <model>".
    public static var device: String {
        "\(client) \(osVersion) \(model)"
    }

    /// X-VC: the build number (CFBundleVersion, 54300 for 5.4.3), as Android's versionCode.
    public static var build: String {
        Bundle.main.versionNumber
    }

    private static let coreVersionLock = NSLock()
    private static var knownCoreVersion = ""

    /// The core's version as last read (readCoreVersion), "" before. Never a
    /// call into the Go runtime: the hang report runs while it may be wedged.
    public static var coreVersion: String {
        coreVersionLock.lock()
        defer { coreVersionLock.unlock() }
        return knownCoreVersion
    }

    /// Reads the core's version from the core (once it is set up), for
    /// `coreVersion`. Not from the hang report.
    @discardableResult
    public static func readCoreVersion() -> String {
        let version = VTVersion()
        coreVersionLock.lock()
        knownCoreVersion = version
        coreVersionLock.unlock()
        return version
    }

    /// Android's X-Bridges for a session's start options: which bridges it
    /// ran, and whether FakeDNS was in its config ("fakeDns=N": the user turned
    /// it off or the self-heal did).
    public static func bridges(_ options: [String: NSObject]?) -> String {
        func has(_ key: String) -> String {
            ((options?[key] as? String)?.isEmpty == false) ? "Y" : "N"
        }
        let fakeDns = ((options?["configContent"] as? String)?.contains("\"dns-fakeip\"") == true) ? "Y" : "N"
        return "xray=\(has(BridgeOrchestrator.optionXray)) outline=\(has(BridgeOrchestrator.optionOutline))"
            + " wireproxy=\(has(BridgeOrchestrator.optionWireproxy)) trusttunnel=\(has(BridgeOrchestrator.optionTrustTunnel))"
            + " fakeDns=\(fakeDns)"
    }

    /// VPN4TV: `phase` goes in X-Phase: where a start or reload hung
    /// (LifecycleWatchdog); `report` in X-Report: the report's name, or the
    /// code of a user report. `completion` hears whether the receiver took it
    /// (HTTP 2xx) once the request has ended, or at once when there is
    /// nothing to send.
    public static func upload(
        _ content: String,
        kind: String,
        phase: String? = nil,
        report: String? = nil,
        bridges: String? = nil,
        completion: (@Sendable (Bool) -> Void)? = nil
    ) {
        guard !content.isEmpty else {
            completion?(false)
            return
        }
        var body = Data(content.utf8)
        if body.count > maxBody {
            body = body.prefix(maxBody)
        }
        var req = URLRequest(url: receiver)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue(kind, forHTTPHeaderField: "X-Kind")
        req.setValue(build, forHTTPHeaderField: "X-VC")
        req.setValue(Bundle.main.version, forHTTPHeaderField: "X-App-Ver")
        req.setValue(client, forHTTPHeaderField: "X-Client")
        req.setValue(String(device.prefix(120)), forHTTPHeaderField: "X-Device")
        req.setValue(ProcessInfo.processInfo.operatingSystemVersionString, forHTTPHeaderField: "X-OS")
        req.setValue(coreVersion, forHTTPHeaderField: "X-Core")
        if let bridges, !bridges.isEmpty { req.setValue(String(bridges.prefix(120)), forHTTPHeaderField: "X-Bridges") }
        if let phase { req.setValue(phase, forHTTPHeaderField: "X-Phase") }
        if let report { req.setValue(String(report.prefix(120)), forHTTPHeaderField: "X-Report") }
        req.httpBody = body
        send(req, kind: kind, then: Mirrors.shared.at("/crash"), completion: completion)
    }

    /// One try, and one at each of `others` (the mirrors of the signed list)
    /// while nobody has answered or the answer is a server's error.
    private static func send(_ req: URLRequest, kind: String, then others: [String], completion: (@Sendable (Bool) -> Void)?) {
        let bytes = req.httpBody?.count ?? 0
        // VPN4TV: a completion handler, not a Swift task: a hang report goes
        // out while the Swift concurrency pool may be what is stuck.
        URLSession.shared.dataTask(with: req) { _, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if let error {
                logger.warning("\(kind, privacy: .public) upload failed: \(error.localizedDescription, privacy: .public)")
            } else {
                logger.info("\(kind, privacy: .public) uploaded: HTTP \(status) (\(bytes) bytes)")
            }
            if status == 0 || status >= 500, let next = others.first, let url = URL(string: next) {
                var again = req
                again.url = url
                send(again, kind: kind, then: Array(others.dropFirst()), completion: completion)
                return
            }
            completion?((200 ..< 300).contains(status))
        }.resume()
    }

    /// Blocking: `upload`, waiting for the answer at most `timeout`. True when
    /// the receiver took it. Never on the main thread.
    public static func uploadAndWait(
        _ content: String,
        kind: String,
        report: String? = nil,
        bridges: String? = nil,
        timeout: TimeInterval = 20
    ) -> Bool {
        final class Result: @unchecked Sendable { var ok = false }
        let result = Result()
        let done = DispatchSemaphore(value: 0)
        upload(content, kind: kind, report: report, bridges: bridges) { ok in
            result.ok = ok
            done.signal()
        }
        return done.wait(timeout: .now() + timeout) == .success && result.ok
    }
}
