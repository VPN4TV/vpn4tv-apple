@testable import Library
import Foundation
import XCTest

/// Port of OutlineDynamicKeysTest.kt.
final class OutlineDynamicKeysTests: XCTestCase {
    private func ports(_ json: String) -> [Int] {
        jsonObject(json).objects("endpoints").map { $0["port"] as? Int ?? -1 }
    }

    func testAnEndpointWhoseDynamicKeyNeverCameIsLeftOutTheOthersKeepTheirPorts() throws {
        let sidecar = """
        {"endpoints":[
            {"dynamicUrl":"ssconf://keys.example/a","port":43890},
            {"url":"ss://YWVzLTI1Ni1nY206c2VjcmV0@1.2.3.4:443#t","port":43891},
            {"dynamicUrl":"ssconf://keys.example/b","url":"  ","port":43892}
        ]}
        """
        XCTAssertEqual(ports(try XCTUnwrap(OutlineDynamicKeys.dropUnresolved(sidecar))), [43891])
    }

    func testNoEndpointWithAKeyLeavesNothingToStart() {
        XCTAssertNil(OutlineDynamicKeys.dropUnresolved(#"{"endpoints":[{"dynamicUrl":"ssconf://keys.example/a","port":43890}]}"#))
    }

    func testASidecarWhereEveryEndpointHasAKeyIsReturnedAsItIs() {
        let sidecar = #"{"endpoints":[{"dynamicUrl":"ssconf://keys.example/a","url":"ss://YWVzLTI1Ni1nY206c2VjcmV0@1.2.3.4:443#t","port":43890}]}"#
        XCTAssertEqual(OutlineDynamicKeys.dropUnresolved(sidecar), sidecar)
    }
}
