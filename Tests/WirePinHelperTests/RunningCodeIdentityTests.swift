import Foundation
import Security
import XCTest
@testable import WirePinHelper

final class RunningCodeIdentityTests: XCTestCase {
    func testRealRunningCodeRequiresExactCDHashAndHardenedRuntimeWithoutDebugging() throws {
        let first = try SignedRunningFixture()
        let second = try SignedRunningFixture(variant: 2)
        let unhardened = try SignedRunningFixture(hardened: false)
        let debug = try SignedRunningFixture(debug: true)
        let binding = try HelperTrustBinding.decode(from: bindingJSON {
            $0["helper"] = ["signingIdentifier": "com.ixayda.WirePin.helper", "cdhash": first.cdhash]
        })
        XCTAssertNoThrow(try RunningCodeIdentity.validate(code: first.code, against: binding.helper))
        XCTAssertThrowsError(try RunningCodeIdentity.validate(code: second.code, against: binding.helper))
        for fixture in [unhardened, debug] {
            let matching = try HelperTrustBinding.decode(from: bindingJSON {
                $0["helper"] = ["signingIdentifier": "com.ixayda.WirePin.helper", "cdhash": fixture.cdhash]
            })
            XCTAssertThrowsError(try RunningCodeIdentity.validate(code: fixture.code, against: matching.helper))
        }
    }

    func testAcceptsExactHardenedHelperWithoutDebugEntitlement() throws {
        let binding = try HelperTrustBinding.decode(from: bindingJSON())
        let snapshot = RunningCodeIdentity.Snapshot(signingIdentifier: "com.ixayda.WirePin.helper", cdhash: String(repeating: "c", count: 40), hardenedRuntime: true, getTaskAllow: false)
        XCTAssertNoThrow(try RunningCodeIdentity.validate(snapshot: snapshot, against: binding.helper))
    }

    func testRejectsWrongCDHashIdentifierRuntimeAndDebugEntitlement() throws {
        let binding = try HelperTrustBinding.decode(from: bindingJSON())
        let snapshots = [
            RunningCodeIdentity.Snapshot(signingIdentifier: "com.ixayda.WirePin.helper", cdhash: String(repeating: "d", count: 40), hardenedRuntime: true, getTaskAllow: false),
            RunningCodeIdentity.Snapshot(signingIdentifier: "com.ixayda.WirePin.Helper", cdhash: String(repeating: "c", count: 40), hardenedRuntime: true, getTaskAllow: false),
            RunningCodeIdentity.Snapshot(signingIdentifier: "com.ixayda.WirePin.helper", cdhash: String(repeating: "c", count: 40), hardenedRuntime: false, getTaskAllow: false),
            RunningCodeIdentity.Snapshot(signingIdentifier: "com.ixayda.WirePin.helper", cdhash: String(repeating: "c", count: 40), hardenedRuntime: true, getTaskAllow: true)
        ]
        for snapshot in snapshots { XCTAssertThrowsError(try RunningCodeIdentity.validate(snapshot: snapshot, against: binding.helper)) }
    }

    func testExactRequirementCompilesAndRejectsThisDifferentRunningProcess() throws {
        let binding = try HelperTrustBinding.decode(from: bindingJSON())
        let requirement = try binding.helper.requirement()
        var code: SecCode?
        XCTAssertEqual(SecCodeCopySelf(SecCSFlags(), &code), errSecSuccess)
        XCTAssertNotEqual(SecCodeCheckValidity(try XCTUnwrap(code), SecCSFlags(), requirement), errSecSuccess)
        XCTAssertThrowsError(try RunningCodeIdentity.validateSelf(against: binding))
    }
}
