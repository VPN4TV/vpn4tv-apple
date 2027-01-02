@testable import Library
import XCTest

/// VPN4TV: what Home warns of: a server left out of a key, a wrong date,
/// another VPN beside ours.
final class HomeNoticeTests: XCTestCase {
    private var suite = ""
    private var before: (() -> UserDefaults?)!

    override func setUp() {
        suite = "vpn4tv.tests.\(UUID().uuidString)"
        before = FilePath.groupDefaults
        let store = UserDefaults(suiteName: suite)
        FilePath.groupDefaults = { store }
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suite)
        FilePath.groupDefaults = before
    }

    func testAServerLeftOutIsToldOnce() {
        LeftOutServers.note([], profileID: 1)
        XCTAssertEqual(LeftOutServers.untold(profileID: 1), [])
        LeftOutServers.note(["DE1", "NL2"], profileID: 1)
        XCTAssertEqual(LeftOutServers.untold(profileID: 1), ["DE1", "NL2"])
        XCTAssertEqual(LeftOutServers.untold(profileID: 2), [], "another key has nothing to do with it")
        LeftOutServers.told(profileID: 1)
        // The same ones at the next refresh are no news, whatever their order.
        LeftOutServers.note(["NL2", "DE1"], profileID: 1)
        XCTAssertEqual(LeftOutServers.untold(profileID: 1), [])
        LeftOutServers.note(["NL2"], profileID: 1)
        XCTAssertEqual(LeftOutServers.untold(profileID: 1), ["NL2"])
        LeftOutServers.note([], profileID: 1)
        XCTAssertEqual(LeftOutServers.untold(profileID: 1), [])
        LeftOutServers.note(["NL2"], profileID: 1)
        XCTAssertEqual(LeftOutServers.untold(profileID: 1), ["NL2"], "it came back and fails again")
    }

    func testADateFromBeforeTheAppIsWrong() {
        XCTAssertFalse(DeviceDate.isWrong())
        XCTAssertTrue(DeviceDate.isWrong(Date(timeIntervalSince1970: 1_577_836_800)))
    }

    #if os(macOS)
        /// A route as the system lists it (route(4)).
        private func route(_ destination: [UInt8], mask: [UInt8]?, index: UInt16, flags: Int32 = RTF_UP) -> [UInt8] {
            func address(_ bytes: [UInt8], _ length: UInt8) -> [UInt8] {
                // The length, the family, the port, the address; rounded up to four.
                let all = [length, UInt8(AF_INET), 0, 0] + bytes
                let real = Array(all.prefix(Int(length)))
                return real + [UInt8](repeating: 0, count: max(4, (Int(length) + 3) & ~3) - real.count)
            }
            var addresses = address(destination, 16) + address([0, 0, 0, 0], 16)
            var header = rt_msghdr()
            header.rtm_index = index
            header.rtm_flags = flags
            header.rtm_addrs = RTA_DST | RTA_GATEWAY
            if let mask {
                header.rtm_addrs |= RTA_NETMASK
                // Only the bytes that are not zero; none of them: no length at all.
                let used = mask.lastIndex { $0 != 0 }.map { $0 + 1 } ?? 0
                addresses += used == 0 ? [0, 0, 0, 0] : address(mask, UInt8(4 + used))
            }
            header.rtm_msglen = UInt16(MemoryLayout<rt_msghdr>.size + addresses.count)
            return withUnsafeBytes(of: header) { Array($0) } + addresses
        }

        func testWhoTakesAllOfTheTraffic() {
            let names: [UInt32: String] = [1: "en0", 2: "utun4", 3: "utun5", 4: "utun6", 5: "bridge100"]
            let table = route([0, 0, 0, 0], mask: [0, 0, 0, 0], index: 1)
                // By the halves, as OpenVPN lays it.
                + route([0, 0, 0, 0], mask: [128, 0, 0, 0], index: 2) + route([128, 0, 0, 0], mask: [128, 0, 0, 0], index: 2)
                // A network of a company.
                + route([10, 0, 0, 0], mask: [255, 0, 0, 0], index: 3)
                // One host, and that is no way to everywhere.
                + route([0, 0, 0, 0], mask: nil, index: 4, flags: RTF_UP | RTF_HOST)
                + route([0, 0, 0, 0], mask: [0, 0, 0, 0], index: 5)
            XCTAssertEqual(OtherVPN.interfacesTakingAll(in: table) { names[$0] }, ["en0", "utun4", "bridge100"])
            XCTAssertEqual(OtherVPN.interfacesTakingAll(in: Array(table.dropLast(7))) { names[$0] }, ["en0", "utun4"], "a table cut short")
        }

        func testThisMac() {
            XCTAssertFalse(OtherVPN.interfacesTakingAll().isEmpty, "the Mac that runs the checks has a network")
            _ = OtherVPN.names()
        }

        func testWhatIsATunnel() {
            XCTAssertEqual(["en0", "utun4", "ipsec0", "ppp0", "bridge100", "tun1"].filter(OtherVPN.isTunnel), ["utun4", "ipsec0", "tun1"])
        }

        func testATrialBuildOnlyAheadOfTheRelease() {
            func build(_ version: String) -> UpdateInfo {
                UpdateInfo(versionName: version, releaseURL: "", downloadURL: "", mirrors: [], releaseNotes: nil, fileSize: 1, sha256: "")
            }
            XCTAssertEqual(MacUpdateFeed.newest(nil, build("5.9.8.1")).versionName, "5.9.8.1")
            XCTAssertEqual(MacUpdateFeed.newest(build("5.9.9"), build("5.9.8.2")).versionName, "5.9.9")
            XCTAssertEqual(MacUpdateFeed.newest(build("5.9.9"), build("5.9.9.1")).versionName, "5.9.9.1")
        }
    #endif
}
