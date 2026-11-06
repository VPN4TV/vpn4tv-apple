@testable import Library
import Foundation
import XCTest

/// The credentials of the bridges, put in at start: the per-process UUID on
/// the xray bridge's VLESS inbounds and on sing-box's vless outbounds to it,
/// the password pair on the socks ones. Port of BridgeAuthTest.kt; keys and
/// hosts below are made up.
final class BridgeAuthTests: XCTestCase {
    private func xray(_ tag: String) -> ProxyConfig {
        ProxyConfig(tag: tag, type: "vless", server: "192.0.2.40", serverPort: 443, outbound: [:],
                    xrayOutbound: ["protocol": "vless", "settings": ["vnext": [[
                        "address": "192.0.2.40", "port": 443,
                        "users": [["id": "5783a3e7-e373-51cd-8642-c83782b807c5", "encryption": "none"]],
                    ]]]])
    }

    /// A vless proxy of the profile's own, on a real server.
    private func nativeVless(_ tag: String) -> ProxyConfig {
        ProxyConfig(tag: tag, type: "vless", server: "192.0.2.60", serverPort: 443,
                    outbound: ["type": "vless", "tag": tag, "server": "192.0.2.60", "server_port": 443,
                               "uuid": "a3482e88-686a-4a58-8126-99c9df64b7bf", "packet_encoding": "xudp"])
    }

    func testTheUuidIsRandomStableAndNeverThePlaceholder() throws {
        let parsed = try XCTUnwrap(UUID(uuidString: BridgeAuth.uuid))
        // Version 4: the high nibble of byte 6.
        XCTAssertEqual(parsed.uuid.6 >> 4, 4)
        XCTAssertEqual(parsed.uuidString.lowercased(), BridgeAuth.uuid)
        XCTAssertNotEqual(BridgeAuth.uuid, BridgeAuth.uuidPlaceholder)
        // One per process: the reload path keeps the running bridge.
        XCTAssertEqual(BridgeAuth.uuid, BridgeAuth.uuid)
        XCTAssertEqual(UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)).uuidString.lowercased(), BridgeAuth.uuidPlaceholder)
    }

    func testTheXraySidecarGetsTheUuidAsItsOnlyClient() throws {
        let generated = try ConfigGenerator.generateFull([xray("X1"), xray("X2")])
        let outText = BridgeAuth.applyToXray(try XCTUnwrap(generated.xrayJSON))
        let inbounds = jsonObject(outText).objects("inbounds")
        XCTAssertEqual(inbounds.count, 2)
        for inbound in inbounds {
            XCTAssertEqual(inbound["protocol"] as? String, "vless")
            let settings = inbound["settings"] as? [String: Any] ?? [:]
            let clients = settings.objects("clients")
            XCTAssertEqual(clients.count, 1)
            XCTAssertEqual(clients.first?["id"] as? String, BridgeAuth.uuid)
            XCTAssertNil(clients.first?["flow"])
            XCTAssertEqual(settings["decryption"] as? String, "none")
        }
        XCTAssertFalse(outText.contains(BridgeAuth.uuidPlaceholder))
        // The outbound to the server keeps its own id.
        XCTAssertTrue(outText.contains("5783a3e7-e373-51cd-8642-c83782b807c5"))
    }

    func testEveryClientOfAVlessInboundIsReplaced() throws {
        // Whatever the sidecar lists (a stray id, a flow), only the UUID gets in.
        var sidecar = jsonObject(try XCTUnwrap(ConfigGenerator.generateFull([xray("X1")]).xrayJSON))
        var inbounds = sidecar.objects("inbounds")
        var settings = inbounds.first?["settings"] as? [String: Any] ?? [:]
        settings["flow"] = "xtls-rprx-vision"
        settings["clients"] = (settings["clients"] as? [Any] ?? []) + [["id": "0f9a8b7c-6d5e-4f3a-9b2c-1d0e9f8a7b6c"]]
        inbounds[0]["settings"] = settings
        sidecar["inbounds"] = inbounds
        let out = jsonObject(BridgeAuth.applyToXray(jsonText(sidecar)))
        let outSettings = out.objects("inbounds").first?["settings"] as? [String: Any] ?? [:]
        XCTAssertEqual(outSettings.objects("clients").map { $0["id"] as? String ?? "" }, [BridgeAuth.uuid])
        XCTAssertNil(outSettings["flow"])
    }

    func testAnOldSocksSidecarKeepsThePasswordAndNoUdp() throws {
        let out = jsonObject(BridgeAuth.applyToXray(try XCTUnwrap(Fixtures.text("config-upgrade/xray-only.json.xray.json"))))
        let settings = out.objects("inbounds").first?["settings"] as? [String: Any] ?? [:]
        XCTAssertEqual(settings["auth"] as? String, "password")
        XCTAssertEqual(settings["udp"] as? Bool, false)
        let account = settings.objects("accounts").first ?? [:]
        XCTAssertEqual(account["user"] as? String, BridgeAuth.username)
        XCTAssertEqual(account["pass"] as? String, BridgeAuth.password)
        XCTAssertNil(settings["clients"])
    }

    func testSingboxGetsTheUuidOnTheOutboundToTheXrayBridgeOnly() throws {
        let generated = try ConfigGenerator.generateFull([xray("XH"), TestProxies.outline("OL"), nativeVless("VL")])
        let outText = BridgeAuth.applyToSingbox(generated.singbox)
        let out = jsonObject(outText)
        let xh = outbound(out, "XH")
        XCTAssertEqual(xh["type"] as? String, "vless")
        XCTAssertEqual(xh["uuid"] as? String, BridgeAuth.uuid)
        XCTAssertNil(xh["username"])
        XCTAssertNil(xh["password"])
        // The socks outbound to the Outline bridge gets the pair, as before.
        let ol = outbound(out, "OL")
        XCTAssertEqual(ol["username"] as? String, BridgeAuth.username)
        XCTAssertEqual(ol["password"] as? String, BridgeAuth.password)
        // A vless proxy of the profile's own is not a bridge.
        XCTAssertEqual(outbound(out, "VL")["uuid"] as? String, "a3482e88-686a-4a58-8126-99c9df64b7bf")
        XCTAssertFalse(outText.contains(BridgeAuth.uuidPlaceholder))
    }

    func testAVlessOutboundToTheBridgeHostWithItsOwnIdIsLeftAlone() {
        let config = jsonText(["outbounds": [[
            "type": "vless", "tag": "mine", "server": BridgePorts.socksHost, "server_port": 1080,
            "uuid": "0f9a8b7c-6d5e-4f3a-9b2c-1d0e9f8a7b6c",
        ]]])
        XCTAssertEqual(BridgeAuth.applyToSingbox(config), config)
        // Not JSON: not ours, back as it came.
        XCTAssertEqual(BridgeAuth.applyToSingbox("{oops"), "{oops")
    }

    func testAnUpgradedProfileGetsTheSameCredentialsAsANewOne() throws {
        let sidecars = ConfigUpgrade.Sidecars(xray: Fixtures.upgrade("xray-only.json.xray.json"), outline: nil, wireproxy: nil, olcrtc: nil)
        let upgraded = ConfigUpgrade.upgrade(try XCTUnwrap(Fixtures.upgrade("xray-only.json")), sidecars)
        let singbox = jsonObject(BridgeAuth.applyToSingbox(try XCTUnwrap(upgraded.json)))
        let sidecar = jsonObject(BridgeAuth.applyToXray(try XCTUnwrap(upgraded.xray)))
        let toBridge = outbound(singbox, "XH 1")
        let inbound = sidecar.objects("inbounds").first ?? [:]
        XCTAssertNotNil(inbound["port"] as? Int)
        XCTAssertEqual(toBridge["server_port"] as? Int, inbound["port"] as? Int)
        let client = (inbound["settings"] as? [String: Any] ?? [:]).objects("clients").first ?? [:]
        XCTAssertEqual(toBridge["uuid"] as? String, client["id"] as? String)
        XCTAssertEqual(toBridge["uuid"] as? String, BridgeAuth.uuid)
    }

    func testLogLinesGiveNeitherThePasswordNorTheUuid() throws {
        let generated = try ConfigGenerator.generateFull([xray("XH"), TestProxies.outline("OL")])
        let singbox = BridgeAuth.applyToSingbox(generated.singbox)
        let sidecar = BridgeAuth.applyToXray(try XCTUnwrap(generated.xrayJSON))
        for text in [singbox, sidecar] {
            let redacted = BridgeAuth.redact(text)
            XCTAssertFalse(redacted.contains(BridgeAuth.uuid))
            XCTAssertFalse(redacted.contains(BridgeAuth.password))
        }
        XCTAssertTrue(BridgeAuth.redact(sidecar).contains("<bridge-uuid>"))
        XCTAssertTrue(BridgeAuth.redact(singbox).contains("<bridge-password>"))
    }
}
