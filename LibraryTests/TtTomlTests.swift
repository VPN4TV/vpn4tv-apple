@testable import Library
import Foundation
import XCTest

/// The TOML of a tt:// link without dns_upstreams (Android's TtToml,
/// TrustTunnelBridge.withoutDnsUpstreams here). Port of TtTomlTest.kt.
final class TtTomlTests: XCTestCase {
    private func trimmingTrailingNewlines(_ text: String) -> String {
        var text = text
        while text.hasSuffix("\n") {
            text.removeLast()
        }
        return text
    }

    func testDropsAOneLineList() {
        let toml = "[endpoint]\nhostname = \"tt.example.org\"\ndns_upstreams = [\"8.8.8.8\", \"1.1.1.1\"]\nusername = \"u\"\n"
        let out = TrustTunnelBridge.withoutDnsUpstreams(toml)
        XCTAssertFalse(out.contains("dns_upstreams"), out)
        XCTAssertEqual(trimmingTrailingNewlines(out) + "\n", "[endpoint]\nhostname = \"tt.example.org\"\nusername = \"u\"\n")
    }

    func testDropsAMultiLineList() {
        let toml = "dns_upstreams = [\n  \"8.8.8.8\",\n  \"1.1.1.1\",\n]\n[endpoint]\nhostname = \"tt.example.org\"\n"
        let out = TrustTunnelBridge.withoutDnsUpstreams(toml)
        XCTAssertFalse(out.contains("dns_upstreams"), out)
        XCTAssertFalse(out.contains("8.8.8.8"), out)
        XCTAssertEqual(trimmingTrailingNewlines(out) + "\n", "[endpoint]\nhostname = \"tt.example.org\"\n")
    }

    func testLeavesTheRestAlone() {
        let toml = "[endpoint]\nhostname = \"tt.example.org\"\naddresses = [\"192.0.2.1:443\"]\n"
        XCTAssertEqual(TrustTunnelBridge.withoutDnsUpstreams(toml), toml)
    }
}
