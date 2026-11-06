@testable import Library
import Foundation
import XCTest

/// Port of FingerprintFilterTest.kt.
final class FingerprintFilterTests: XCTestCase {
    private func proxy(_ tag: String, _ fp: String?) -> ProxyConfig {
        var outbound: [String: Any] = ["type": "vless", "tag": tag]
        if let fp {
            outbound["tls"] = ["enabled": true, "utls": ["enabled": true, "fingerprint": fp]]
        }
        return ProxyConfig(tag: tag, type: "vless", server: "192.0.2.1", serverPort: 443, outbound: outbound)
    }

    func testKnownFingerprintsPassUnknownOnesDoNot() {
        for fp in ["chrome", "Chrome", "", "edge", "hellochrome_120", "HelloChrome_120", "hellochrome_120_pq", "hellofirefox_120", "randomized"] {
            XCTAssertTrue(ProxyParser.knownFingerprint(proxy("A", fp)), fp)
        }
        XCTAssertTrue(ProxyParser.knownFingerprint(proxy("A", nil)), "no tls")
        XCTAssertFalse(ProxyParser.knownFingerprint(proxy("C", "netscape_4")))
    }

    func testTheFingerprintIsNeverRewritten() {
        let p = proxy("B", "hellochrome_120")
        _ = ProxyParser.knownFingerprint(p)
        let utls = (p.outbound["tls"] as? [String: Any])?["utls"] as? [String: Any]
        XCTAssertEqual(utls?["fingerprint"] as? String, "hellochrome_120")
    }
}
