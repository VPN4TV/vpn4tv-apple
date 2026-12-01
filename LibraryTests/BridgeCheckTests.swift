@testable import Library
import Darwin
import Foundation
import XCTest

/// The bridges' check and xray's lines for Send to support, and the app.txt
/// part they go into (Android's BridgeCheckTest and SessionJournalTest, 5.7.0).
final class BridgeCheckTests: XCTestCase {
    func testThePortsAreTheOutboundsToALocalBridgeOnceEach() {
        let config = """
        {"outbounds":[
            {"type":"socks","tag":"a","server":"127.0.0.1","server_port":42890},
            {"type":"socks","tag":"b","server":"127.0.0.1","server_port":42890},
            {"type":"socks","tag":"c","server":"127.0.0.1","server_port":43890},
            {"type":"vless","tag":"d","server":"example.com","server_port":443},
            {"type":"socks","tag":"e","server":"127.0.0.2","server_port":1080},
            {"type":"direct","tag":"direct"}
        ]}
        """
        XCTAssertEqual(BridgeCheck.portsOf(config), [42890, 43890])
        XCTAssertEqual(BridgeCheck.portsOf("not json"), [])
    }

    func testTheLineNamesEachBridgeByItsThousand() {
        let line = BridgeCheck.line(
            [20340, 20341, 21340, 24340, 26000],
            base: 20000,
            results: [20340: "accepts in 2 ms", 20341: "no answer in 1.5 s", 21340: "refused"]
        )
        XCTAssertEqual(line, "bridges: xray :20340 accepts in 2 ms, :20341 no answer in 1.5 s; outline :21340 refused; trusttunnel :24340 not checked; bridge :26000 not checked")
        XCTAssertEqual(BridgeCheck.bridgeOf(19999, base: 20000), "bridge")
        let many = Array(30000 ..< 30030)
        XCTAssertTrue(BridgeCheck.line(many, base: 30000, results: [:]).hasSuffix("; 6 more not checked"))
        XCTAssertNil(BridgeCheck.reportLine([], base: 20000))
    }

    func testTheProbeTellsAListenerFromAPortNobodyHolds() throws {
        let listener = try XCTUnwrap(Self.listen())
        defer { close(listener.fd) }
        // A port that was free a moment ago: bound, then closed.
        let gone = try XCTUnwrap(Self.listen())
        close(gone.fd)
        let results = BridgeCheck.probe([listener.port, gone.port])
        XCTAssertTrue(results[listener.port]?.hasPrefix("accepts in ") == true, "\(results)")
        XCTAssertEqual(results[gone.port], "refused")
    }

    func testXrayLinesLoseNamesAndAddressesButTheBridgesOwn() {
        let lines = SupportState.xrayLines(
            "17:39:30 [Info] app/proxyman/outbound: failed to process outbound traffic > common/retry: [dial tcp 203.0.113.9:443: i/o timeout] (and 3 more times, the last at 17:39:40)\n" +
                "17:39:31 [Warning] failed to handler mux client connection > tcp:www.youtube.com:443 via [2001:db8::1]:8443\n" +
                "17:39:32 [Warning] core: Xray 26.3.27 started\n" +
                "17:39:33 [Info] listening TCP on 127.0.0.1:42890\n"
        )
        XCTAssertEqual(lines, [
            "xray: 17:39:30 [Info] app/proxyman/outbound: failed to process outbound traffic > common/retry: [dial tcp <address>:443: i/o timeout] (and 3 more times, the last at 17:39:40)",
            "xray: 17:39:31 [Warning] failed to handler mux client connection > tcp:<name>:443 via [<address>]:8443",
            "xray: 17:39:32 [Warning] core: Xray 26.3.27 started",
            "xray: 17:39:33 [Info] listening TCP on 127.0.0.1:42890",
        ])
    }

    func testTheRequestIsNeverTakenForReloadOptions() {
        XCTAssertThrowsError(try ExtensionStartOptions.decode(SupportState.request))
        XCTAssertEqual(SupportState.decode(SupportState.encode(["xray: a", "bridges: b"])), ["xray: a", "bridges: b"])
        XCTAssertEqual(SupportState.decode(nil), [])
    }

    func testAppTxtHoldsTheStateThenThePreviousSessionScrubbed() throws {
        let text = try XCTUnwrap(ReportUploader.appText(
            state: ["xray: 17:39:32 [Warning] core: Xray 26.3.27 started", "bridges: xray :42890 accepts in 1 ms"],
            previousSession: [
                "vpn: on, started at 11-26 17:39:21",
                "17:40:00 WARN outline key from https://keys.example/secret/path failed",
                "17:40:01 WARN \"password\": \"x\"",
                "— ended: the VPN extension ended with the VPN on, without a stop —",
            ],
            hwid: nil
        ))
        let lines = text.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines[0], "xray: 17:39:32 [Warning] core: Xray 26.3.27 started")
        XCTAssertEqual(lines[2], RunJournal.header)
        XCTAssertTrue(lines.contains("17:40:00 WARN outline key from https://keys.example/… failed"), text)
        XCTAssertFalse(text.contains("password"))
        XCTAssertEqual(lines.last, "— ended: the VPN extension ended with the VPN on, without a stop —")
        // Still one part each: the analyzer splits on "===== name =====" lines.
        XCTAssertNil(text.range(of: #"(?m)^===== .+ =====$"#, options: .regularExpression))
        XCTAssertNil(ReportUploader.appText(state: [], previousSession: [], hwid: nil))
    }

    /// A listening socket on 127.0.0.1 and the port the system gave it.
    private static func listen() -> (fd: Int32, port: Int)? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        inet_pton(AF_INET, "127.0.0.1", &address.sin_addr)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, length) == 0 && Darwin.listen(fd, 4) == 0 && getsockname(fd, $0, &length) == 0
            }
        }
        guard bound else {
            close(fd)
            return nil
        }
        return (fd, Int(UInt16(bigEndian: address.sin_port)))
    }
}
