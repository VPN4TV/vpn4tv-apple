@testable import Library
import Foundation
import XCTest

/// What the logs may hold: the site a core line is about, the path of a link,
/// the core's and the Xray bridge's log levels. Port of LogPrivacyTest.kt;
/// keys and hosts below are made up.
final class LogPrivacyTests: XCTestCase {
    func testCoreLinesLoseTheSite() {
        XCTAssertEqual(
            LogPrivacy.redactCoreLine("+0300 2026-11-08 12:00:00 INFO [1 0ms] outbound/vless[DE]: outbound connection to www.youtube.com:443"),
            "+0300 2026-11-08 12:00:00 INFO [1 0ms] outbound/vless[DE]: outbound connection to …"
        )
        XCTAssertEqual(
            LogPrivacy.redactCoreLine("ERROR [2 5.0s] connection: open connection to youtube.com:443 using outbound/vless[DE]: dial tcp 1.2.3.4:443: i/o timeout"),
            "ERROR [2 5.0s] connection: open connection to … using outbound/vless[DE]: dial tcp 1.2.3.4:443: i/o timeout"
        )
        XCTAssertEqual(
            LogPrivacy.redactCoreLine("ERROR [3 1.0s] connection: open packet connection to 8.8.8.8:53 using outbound/direct[direct]: EOF"),
            "ERROR [3 1.0s] connection: open packet connection to … using outbound/direct[direct]: EOF"
        )
        XCTAssertEqual(
            LogPrivacy.redactCoreLine("ERROR dns: exchange failed for youtube.com. IN A: context deadline exceeded"),
            "ERROR dns: exchange failed for … IN A: context deadline exceeded"
        )
        XCTAssertEqual(
            LogPrivacy.redactCoreLine("ERROR connection: open connection to youtube.com:443 using outbound/direct[direct]: dial tcp: lookup youtube.com on 8.8.8.8:53: no such host"),
            "ERROR connection: open connection to … using outbound/direct[direct]: dial tcp: lookup … on 8.8.8.8:53: no such host"
        )
        XCTAssertEqual(
            LogPrivacy.redactCoreLine("WARN router: pre-match: reject tcp connection from 172.19.0.1:4000 to fake destination youtube.com: a resolve action is required"),
            "WARN router: pre-match: reject tcp connection from 172.19.0.1:4000 to fake destination …: a resolve action is required"
        )
        XCTAssertEqual(LogPrivacy.redactCoreLine("ERROR dns: lookup failed for youtube.com: timeout"), "ERROR dns: lookup failed for …: timeout")
    }

    func testInfoLinesOfDebugBuildsLoseNamesAppsAndNetworks() {
        XCTAssertEqual(
            LogPrivacy.redactCoreLine("11:18:06 INFO[0034] dns: exchanged A example.com. 600 IN A 198.18.0.4"),
            "11:18:06 INFO[0034] dns: exchanged A …"
        )
        XCTAssertEqual(LogPrivacy.redactCoreLine("INFO dns: cached AAAA example.com. 60 IN AAAA fc00::4"), "INFO dns: cached AAAA …")
        XCTAssertEqual(
            LogPrivacy.redactCoreLine("INFO router: found package name: com.google.android.youtube"),
            "INFO router: found package name: …"
        )
        XCTAssertEqual(
            LogPrivacy.redactCoreLine("INFO network: WIFI state changed: SSID=Home, BSSID=aa:bb:cc:dd:ee:ff"),
            "INFO network: WIFI state changed: …"
        )
        XCTAssertEqual(
            LogPrivacy.redactCoreLine("ERROR dns: response rejected for youtube.com. IN A: refused"),
            "ERROR dns: response rejected for … IN A: refused"
        )
        XCTAssertEqual(LogPrivacy.redactCoreLine("INFO router: found user id: 0"), "INFO router: found user id: 0")
    }

    func testOtherCoreLinesStayAsTheyAre() {
        for line in [
            "INFO russia-direct: on [lists 7]",
            "WARN inbound/tun[tun-in]: updated default interface en0, index 30",
            "ERROR outbound/urltest[auto]: outbound/vless[DE]: context deadline exceeded",
        ] {
            XCTAssertEqual(LogPrivacy.redactCoreLine(line), line)
        }
    }

    func testLinksKeepTheirSchemeAndTheHostOfAnHttpLink() {
        XCTAssertEqual(LogPrivacy.link("https://api.vpn4tv.com/sub/SECRET-TOKEN?flag=1"), "https://api.vpn4tv.com/…")
        XCTAssertEqual(LogPrivacy.link("https://user:pass@example.org:8443/x"), "https://example.org/…")
        XCTAssertEqual(LogPrivacy.link("vless://0b1c-uuid@1.2.3.4:443?type=tcp&security=reality#Germany"), "vless://…")
        XCTAssertEqual(LogPrivacy.link("ssconf://keys.example.org/abc/def#Outline"), "ssconf://…")
        XCTAssertEqual(LogPrivacy.link(""), "")
        XCTAssertEqual(LogPrivacy.link("not a link"), "…")
    }

    func testMessagesLoseThePathsOfTheirLinks() {
        XCTAssertEqual(
            LogPrivacy.redactLinks("bad response: https://api.vpn4tv.com/sub/SECRET"),
            "bad response: https://api.vpn4tv.com/…"
        )
        XCTAssertEqual(
            LogPrivacy.redactLinks("no answer from https://bell.a4e.ar/sub/SECRET in 5000 ms"),
            "no answer from https://bell.a4e.ar/… in 5000 ms"
        )
        XCTAssertEqual(LogPrivacy.redactLinks("plain text"), "plain text")
    }

    func testErrorsKeepTheirTypeAndLoseLinks() {
        let failure = NSError(domain: "test", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "no answer from vless://SECRET@1.2.3.4:443?type=tcp#DE",
        ])
        let line = LogPrivacy.error(failure)
        XCTAssertFalse(line.contains("SECRET"), line)
        XCTAssertEqual(line, "NSError: no answer from vless://…")
        XCTAssertEqual(LogPrivacy.error(nil), "")
    }

    func testReleaseBuildsRunTheCoreAtWarn() throws {
        let config = #"{"log":{"level":"info","timestamp":true},"outbounds":[]}"#
        let release = try XCTUnwrap(JSON.object(LogPrivacy.applyCoreLevel(config, debug: false)))
        let log = try XCTUnwrap(release["log"] as? [String: Any])
        XCTAssertEqual(log["level"] as? String, "warn")
        XCTAssertEqual(log["timestamp"] as? Bool, true)
        XCTAssertNotNil(release["outbounds"])
        XCTAssertEqual(LogPrivacy.applyCoreLevel(config, debug: true), config)
        let noLog = try XCTUnwrap(JSON.object(LogPrivacy.applyCoreLevel(#"{"outbounds":[]}"#, debug: false)))
        XCTAssertEqual((noLog["log"] as? [String: Any])?["level"] as? String, "warn")
    }

    func testReleaseBuildsRunXrayWithoutTheAccessLog() {
        let release = LogPrivacy.xrayLog(debug: false)
        XCTAssertEqual(release["loglevel"] as? String, "warning")
        XCTAssertEqual(release["access"] as? String, "none")
        XCTAssertEqual(release["dnsLog"] as? Bool, false)
        XCTAssertEqual(LogPrivacy.xrayLog(debug: true) as NSDictionary, ["loglevel": "warning"] as NSDictionary)
    }
}
