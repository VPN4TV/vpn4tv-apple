import GRDB
import Libbox
@testable import Library
import XCTest

#if os(macOS)
    /// Chosen programs of the Mac past the VPN, or only they through it (PerApp).
    final class PerAppTests: XCTestCase {
        private let bundles = ["/Applications/Google Chrome.app", "/Applications/Safari.app"]

        private func config() throws -> String {
            ConfigTransforms.timePastTunnel(ConfigTransforms.injectBypassLanRule(try ConfigGenerator.generateFull([TestProxies.native()]).singbox))
        }

        private func rules(_ json: String) -> [[String: Any]] { (jsonObject(json)["route"] as? [String: Any])?["rules"] as? [[String: Any]] ?? [] }
        private func final(_ json: String) -> String? { (jsonObject(json)["route"] as? [String: Any])?["final"] as? String }

        func testAProgramIsEverythingInsideItsBundle() throws {
            func matches(_ bundle: String, _ path: String) -> Bool { PerApp.patterns([bundle]).contains { path.range(of: $0, options: .regularExpression) != nil } }
            let helper = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/143.0/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"
            XCTAssertTrue(matches(bundles[0], helper))
            XCTAssertTrue(matches("/Users/a/Applications/Google Chrome.app", helper), "wherever the bundle lies")
            XCTAssertFalse(matches("/Applications/Chrome.app", helper))
            XCTAssertTrue(matches("/Applications/C++ (x).app", "/Applications/C++ (x).app/Contents/MacOS/c"))
            XCTAssertFalse(matches("/Applications/AxB.app", "/Applications/A.B.app/Contents/MacOS/a"))
            XCTAssertTrue(matches(bundles[1], "/System/Volumes/Preboot/Cryptexes/OS/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.Networking.xpc/Contents/MacOS/com.apple.WebKit.Networking"))
            XCTAssertEqual(PerApp.patterns(["/usr/bin/curl", "/Applications/.app", ""]), [])
        }

        func testTheRuleStandsBeforeEveryRuleThatDecidesByTheAddress() throws {
            let plain = try config()
            let out = PerApp.apply(plain, mode: .exclude, bundles: bundles)
            let before = rules(plain), after = rules(out)
            XCTAssertEqual(after.count, before.count + 1)
            let at = try XCTUnwrap(after.firstIndex { $0["process_path_regex"] != nil })
            XCTAssertEqual(after[at].str("outbound"), "direct")
            XCTAssertTrue(after[..<at].allSatisfy { ["sniff", "hijack-dns"].contains($0.str("action")) || ($0["rules"] as? [[String: Any]])?.contains { $0["ip_is_private"] != nil } == true }, "\(after)")
            XCTAssertEqual(final(out), final(plain))
            // Only they: the rest goes direct.
            let only = PerApp.apply(plain, mode: .include, bundles: bundles)
            XCTAssertEqual(rules(only)[at].str("outbound"), final(plain))
            XCTAssertEqual(final(only), "direct")
            for (mode, chosen) in [(PerApp.Mode.off, bundles), (.exclude, []), (.include, []), (.include, ["/usr/bin/curl"])] {
                XCTAssertEqual(PerApp.apply(plain, mode: mode, bundles: chosen), plain, "nothing chosen shapes nothing")
            }
            XCTAssertEqual(PerApp.apply(out, mode: .exclude, bundles: bundles), out, "once")
            let foreign = #"{"outbounds":[{"tag":"x"}],"route":{"rules":[],"final":"x"}}"#
            XCTAssertEqual(PerApp.apply(foreign, mode: .exclude, bundles: bundles), foreign)
        }

        func testRussiaDirectAndTheCoreTakeIt() throws {
            for mode in [PerApp.Mode.exclude, .include] {
                let result = RussiaDirect.apply(PerApp.apply(try config(), mode: mode, bundles: bundles), RussiaDirect.Options())
                XCTAssertTrue(result.applied, "\(mode): \(result.state)")
                let all = rules(result.json)
                let own = try XCTUnwrap(all.firstIndex { $0["process_path_regex"] != nil }), torrents = try XCTUnwrap(all.firstIndex { $0["protocol"] as? [String] == ["bittorrent"] })
                XCTAssertLessThan(own, torrents)
                var error: NSError?
                LibboxCheckConfig(result.json, &error)
                XCTAssertNil(error, "\(mode)")
            }
        }

        func testTheChoiceOfTheFormerProgramIsTakenOver() throws {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".db")
            defer { try? FileManager.default.removeItem(at: file) }
            XCTAssertNil(PerApp.former(file), "no former program")
            func keep(_ json: String) throws {
                try DatabaseQueue(path: file.path).write { db in
                    try db.execute(sql: "CREATE TABLE IF NOT EXISTS preferences (name TEXT PRIMARY KEY, data BLOB)")
                    try db.execute(sql: "INSERT OR REPLACE INTO preferences VALUES ('vpn4tv-per-app', ?)", arguments: [Data(json.utf8)])
                }
            }
            try keep(#"{"mode":"exclude","apps":["Safari","Google Chrome Helper (Renderer)","Google Chrome","Nobody Has This"]}"#)
            let former = try XCTUnwrap(PerApp.former(file))
            XCTAssertEqual(former.mode, .exclude)
            XCTAssertEqual(former.bundles, ["/Applications/Safari.app", "/Applications/Google Chrome.app", "/Applications/Nobody Has This.app"])
            try keep(#"{"mode":"off","apps":["Safari"]}"#)
            XCTAssertNil(PerApp.former(file))
        }

        func testTheOwnerOfAConnectionIsFound() throws {
            let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            defer { close(socket) }
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let port = try withUnsafeMutablePointer(to: &address) { pointer -> UInt16 in
                try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    XCTAssertEqual(Darwin.bind(socket, $0, size), 0)
                    XCTAssertEqual(Darwin.listen(socket, 1), 0)
                    XCTAssertEqual(getsockname(socket, $0, &size), 0)
                }
                return UInt16(bigEndian: pointer.pointee.sin_port)
            }
            let program = Process()
            program.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
            program.arguments = ["127.0.0.1", "\(port)"]
            program.standardInput = Pipe()
            try program.run()
            defer { program.terminate() }
            var peer = sockaddr_in()
            let connection = withUnsafeMutablePointer(to: &peer) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(socket, $0, &size) } }
            defer { close(connection) }
            let owner = ConnectionOwnerLookup.find(ipProtocol: IPPROTO_TCP, sourceAddress: "127.0.0.1", sourcePort: Int32(UInt16(bigEndian: peer.sin_port)), destinationAddress: "127.0.0.1", destinationPort: Int32(port))
            XCTAssertEqual(owner?.processPath, "/usr/bin/nc")
        }
    }
#endif
