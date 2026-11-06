@testable import Library
import Foundation
import XCTest

/// The check a rule-set file passes before the core may read it, on the files
/// bundled in Library.framework (Library/RuleSets). Port of RuleSetFilesTest.kt.
final class RuleSetFilesTests: XCTestCase {
    private func bundled(_ name: String, _ ext: String) -> URL? {
        RuleSetFiles.bundle.url(forResource: name, withExtension: ext)
            ?? RuleSetFiles.bundle.url(forResource: name, withExtension: ext, subdirectory: "RuleSets")
    }

    private func asset(_ set: RussiaDirectLists.RuleSetFile) throws -> URL {
        try XCTUnwrap(bundled(set.resourceName, set.resourceExtension), "\(set.resourceName).\(set.resourceExtension)")
    }

    func testTheBundledFilesCheckOut() throws {
        for set in RussiaDirectLists.ruleSets {
            let url = try asset(set)
            XCTAssertNil(RuleSetFiles.problem(try Data(contentsOf: url), set), set.resourceName)
            XCTAssertNil(RuleSetFiles.problem(atPath: url.path, set), set.resourceName)
        }
    }

    func testTheConstantsMatchSourceJson() throws {
        let source = jsonObject(try String(contentsOf: try XCTUnwrap(bundled("SOURCE", "json")), encoding: .utf8))
        XCTAssertEqual(source["revision"] as? String, RussiaDirectLists.revision)
        XCTAssertEqual(source["srs_max_version"] as? Int, Int(RussiaDirectLists.srsMaxVersion))
        for entry in source.objects("rule_sets") {
            let matching = RussiaDirectLists.ruleSets.filter { $0.tag == entry["tag"] as? String }
            XCTAssertEqual(matching.count, 1, "\(entry["tag"] ?? "?")")
            guard let set = matching.first else { continue }
            XCTAssertEqual("\(set.resourceName).\(set.resourceExtension)", entry["file"] as? String)
            XCTAssertEqual(set.size, entry["size"] as? Int)
            XCTAssertEqual(set.sha256, entry["sha256"] as? String)
        }
    }

    func testADamagedFileIsRefused() throws {
        let set = RussiaDirectLists.geoip
        let good = try Data(contentsOf: try asset(set))
        func edited(_ edit: (inout Data) -> Void) -> Data {
            var bytes = good
            edit(&bytes)
            return bytes
        }
        let cases: [(String, Data)] = [
            ("truncated", good.prefix(4000)),
            ("longer", good + Data([0])),
            ("no signature", edited { $0[0] = UInt8(ascii: "X") }),
            ("version 0", edited { $0[3] = 0 }),
            ("version above the core's", edited { $0[3] = RussiaDirectLists.srsMaxVersion + 1 }),
            ("one bit flipped", edited { $0[good.count / 2] ^= 1 }),
            ("empty", Data()),
        ]
        for (name, bytes) in cases {
            XCTAssertNotNil(RuleSetFiles.problem(bytes, set), name)
        }
    }

    func testAMissingOrWrongSizedFileIsRefused() throws {
        let set = RussiaDirectLists.geosite
        XCTAssertEqual(RuleSetFiles.problem(atPath: "does-not-exist.srs", set), "missing")
        let other = try asset(RussiaDirectLists.geoip)
        XCTAssertTrue(RuleSetFiles.problem(atPath: other.path, set)?.hasPrefix("size") == true)
    }
}
