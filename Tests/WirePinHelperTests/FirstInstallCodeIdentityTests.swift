import Darwin
import Foundation
import Security
import XCTest
import WirePinCore
@testable import WirePinHelper

final class FirstInstallCodeIdentityTests: XCTestCase {
    func testSourceAppMustHavePinnedIdentityAndSealedMatchingRevision() throws {
        let app = try SignedInstallApp()
        XCTAssertNoThrow(try RunningCodeIdentity.validateSourceApp(app.request()))
        XCTAssertThrowsError(try RunningCodeIdentity.validateSourceApp(app.request(revision: String(repeating: "d", count: 40))))
        let wrongPin = try ExactCodeIdentity(signingIdentifier: "com.ixayda.WirePin.InstallProbeSigned", cdhash: String(repeating: "e", count: 40))
        XCTAssertThrowsError(try RunningCodeIdentity.validateSourceApp(app.request(identity: wrongPin)))
        try (String(repeating: "d", count: 40) + "\n").write(to: app.revisionFile, atomically: false, encoding: .utf8)
        // Even a matching requested revision cannot authorize a resource changed after signing.
        XCTAssertThrowsError(try RunningCodeIdentity.validateSourceApp(app.request(revision: String(repeating: "d", count: 40))))
    }

    func testSourceAppAcceptsExactlyPinnedDebugBuilds() throws {
        for app in [try SignedInstallApp(hardened: false), try SignedInstallApp(debug: true), try SignedInstallApp(hardened: false, debug: true)] {
            XCTAssertNoThrow(try RunningCodeIdentity.validateSourceApp(app.request()))
        }
    }

    func testStaticHelperStillRequiresHardenedRuntimeAndNoDebugEntitlement() throws {
        for helper in [try SignedRunningFixture(hardened: false), try SignedRunningFixture(debug: true)] {
            let expected = try ExactCodeIdentity(signingIdentifier: "com.ixayda.WirePin.helper", cdhash: helper.cdhash)
            XCTAssertThrowsError(try RunningCodeIdentity.validateStatic(path: helper.directory.appendingPathComponent("fixture").path, against: expected))
        }
    }

    func testStaticHelperPinRejectsDifferentBinary() throws {
        let first = try SignedRunningFixture()
        let second = try SignedRunningFixture(variant: 2)
        let expected = try ExactCodeIdentity(signingIdentifier: "com.ixayda.WirePin.helper", cdhash: first.cdhash)
        XCTAssertNoThrow(try RunningCodeIdentity.validateStatic(path: first.directory.appendingPathComponent("fixture").path, against: expected))
        XCTAssertThrowsError(try RunningCodeIdentity.validateStatic(path: second.directory.appendingPathComponent("fixture").path, against: expected))
        XCTAssertTrue(try RunningCodeIdentity.executablePath().hasPrefix("/"))
    }

    func testSubprocessHasBoundedRuntimeAndPreservesExitStatus() throws {
        XCTAssertEqual(try BoundedProcess.run(executable: "/usr/bin/true", arguments: []), 0)
        XCTAssertEqual(try BoundedProcess.run(executable: "/usr/bin/false", arguments: []), 1)
        let start = ContinuousClock.now
        XCTAssertThrowsError(try BoundedProcess.run(executable: "/bin/sleep", arguments: ["10"], timeout: 0.05))
        XCTAssertLessThan(start.duration(to: .now), .seconds(2))
    }
}

private final class SignedInstallApp {
    let directory: URL
    let app: URL
    let revisionFile: URL
    let identity: ExactCodeIdentity

    init(hardened: Bool = true, debug: Bool = false) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        app = directory.appendingPathComponent("WirePin.app")
        let contents = app.appendingPathComponent("Contents")
        let binaries = contents.appendingPathComponent("MacOS")
        let resources = contents.appendingPathComponent("Resources")
        try FileManager.default.createDirectory(at: binaries, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        revisionFile = resources.appendingPathComponent("FullGitRevision.txt")
        try (String(repeating: "a", count: 40) + "\n").write(to: revisionFile, atomically: true, encoding: .utf8)
        let plist: [String: Any] = ["CFBundleIdentifier": "com.ixayda.WirePin.InstallProbeSigned", "CFBundleExecutable": "WirePin", "CFBundlePackageType": "APPL", "CFBundleVersion": "1"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        let source = directory.appendingPathComponent("main.c")
        try "int main(void) { return 0; }\n".write(to: source, atomically: true, encoding: .utf8)
        let executable = binaries.appendingPathComponent("WirePin")
        XCTAssertEqual(try BoundedProcess.run(executable: "/usr/bin/xcrun", arguments: ["clang", source.path, "-o", executable.path]), 0)
        var arguments = ["--force", "--sign", "-", "--identifier", "com.ixayda.WirePin.InstallProbeSigned"]
        if hardened { arguments += ["--options", "runtime"] }
        if debug {
            let entitlement = directory.appendingPathComponent("debug.plist")
            try PropertyListSerialization.data(fromPropertyList: ["com.apple.security.get-task-allow": true], format: .xml, options: 0).write(to: entitlement)
            arguments += ["--entitlements", entitlement.path]
        }
        XCTAssertEqual(try BoundedProcess.run(executable: "/usr/bin/codesign", arguments: arguments + [app.path]), 0)
        var code: SecStaticCode?
        XCTAssertEqual(SecStaticCodeCreateWithPath(app as CFURL, SecCSFlags(), &code), errSecSuccess)
        var information: CFDictionary?
        XCTAssertEqual(SecCodeCopySigningInformation(try XCTUnwrap(code), SecCSFlags(rawValue: kSecCSSigningInformation), &information), errSecSuccess)
        let fields = try XCTUnwrap(information as? [String: Any])
        let hash = try XCTUnwrap(fields[kSecCodeInfoUnique as String] as? Data)
        identity = try ExactCodeIdentity(signingIdentifier: "com.ixayda.WirePin.InstallProbeSigned", cdhash: hash.map { String(format: "%02x", $0) }.joined())
    }

    func request(revision: String = String(repeating: "a", count: 40), identity: ExactCodeIdentity? = nil) throws -> FirstInstallRequest {
        try FirstInstallRequest(requestID: UUID(), managedUID: 501, appPath: app.path, app: identity ?? self.identity,
                                helper: ExactCodeIdentity(signingIdentifier: "com.ixayda.WirePin.helper", cdhash: String(repeating: "c", count: 40)), revision: revision)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}
