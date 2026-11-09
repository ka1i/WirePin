import Foundation
import Testing
import WirePinCore
@testable import WirePin

struct HelperInstallBootstrapTests {
    @Test func shellArgumentsRemainLiteral() throws {
        let input = "spaces 'quote' \"double\" $HOME $(touch /tmp/DO_NOT_CREATE) `false`\nnext"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "printf '%s' " + HelperInstallBootstrap.shellQuote(input)]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(String(data: data, encoding: .utf8) == input)
    }

    @Test func receiptMustMatchSubmittedRequest() throws {
        let expected = UUID()
        let data = try JSONEncoder().encode(FirstInstallReceipt(requestID: UUID(), outcome: .installed))
        #expect(throws: HelperInstallError.invalidResponse) {
            try HelperInstallBootstrap.decodeReceipt(String(decoding: data, as: UTF8.self), requestID: expected)
        }
        let matching = try JSONEncoder().encode(FirstInstallReceipt(requestID: expected, outcome: .installed))
        #expect(try HelperInstallBootstrap.decodeReceipt(String(decoding: matching, as: UTF8.self), requestID: expected).outcome == .installed)
    }

    @Test func maintenanceReceiptMustMatchRequestAndOperation() throws {
        let request = try FirstInstallRequest(requestID: UUID(), managedUID: 501, appPath: "/Applications/WirePin.app",
            app: ExactCodeIdentity(signingIdentifier: "com.ixayda.WirePin.Test", cdhash: String(repeating: "a", count: 40)),
            helper: ExactCodeIdentity(signingIdentifier: HelperServiceIdentity.helperIdentifier, cdhash: String(repeating: "b", count: 40)), revision: String(repeating: "c", count: 40))
        let maintenance = HelperMaintenanceRequest(operation: .restart, authorization: request)
        let wrong = HelperMaintenanceReceipt(requestID: request.requestID, operation: .uninstall, outcome: .completed)
        #expect(throws: HelperInstallError.invalidResponse) {
            try HelperInstallBootstrap.decodeMaintenanceReceipt(String(decoding: HelperMaintenanceCodec.encodeReceipt(wrong), as: UTF8.self), request: maintenance)
        }
        let source = try HelperInstallBootstrap.script(helperURL: URL(fileURLWithPath: "/helper"), maintenance: maintenance)
        #expect(source.contains("--maintain"))
        #expect(source.contains("codesign --verify --strict"))
    }

    @Test func authorizationCancellationIsDistinctFromFailure() {
        #expect(HelperInstallBootstrap.authorizationFailure(number: -128) == .authorizationCancelled)
        #expect(HelperInstallBootstrap.authorizationFailure(number: -60005) == .authorizationFailed)
        #expect(HelperInstallBootstrap.authorizationFailure(number: nil) == .authorizationFailed)
    }

    @Test func oversizedAndMalformedReceiptsAreRejected() {
        for output in ["success", "", String(repeating: "x", count: 16_385)] {
            #expect(throws: HelperInstallError.invalidResponse) {
                try HelperInstallBootstrap.decodeReceipt(output, requestID: UUID())
            }
        }
    }
}

struct HelperInstallPayloadTests {
    @Test func builtAppSuppliesItsOwnPinnedIdentityAndFullRevision() throws {
        let prepared = try HelperInstaller.prepare()
        #expect(prepared.request.app.signingIdentifier == Bundle.main.bundleIdentifier)
        #expect(prepared.request.helper.cdhash == BuiltHelperIdentity.cdhash)
        #expect(prepared.request.revision.utf8.count == 40)
        #expect(prepared.request.managedUID == getuid())
        #expect(prepared.request.installation.appIdentifier == Bundle.main.bundleIdentifier)
        #expect(prepared.helper.lastPathComponent == HelperServiceIdentity.helperIdentifier)
    }
}

@MainActor
struct HelperNativeAuthorizationTests {
    @Test func nativeCancellationIsMappedWithoutExecutingAnInstall() {
        #expect(throws: HelperInstallError.authorizationCancelled) {
            try HelperInstallBootstrap.authorize("error number -128")
        }
    }

    @Test func generatedAuthorizationScriptCompilesWithoutRunning() throws {
        let app = try ExactCodeIdentity(signingIdentifier: "com.ixayda.WirePin.HelperProbe", cdhash: String(repeating: "a", count: 40))
        let helper = try ExactCodeIdentity(signingIdentifier: HelperServiceIdentity.helperIdentifier, cdhash: String(repeating: "b", count: 40))
        let request = try FirstInstallRequest(requestID: UUID(), managedUID: 501,
                                             appPath: "/Applications/Weird ' \" $() `x`.app", app: app, helper: helper,
                                             revision: String(repeating: "c", count: 40))
        let source = try HelperInstallBootstrap.script(helperURL: URL(fileURLWithPath: request.appPath + "/helper"), request: request)
        let script = try #require(NSAppleScript(source: source))
        var error: NSDictionary?
        #expect(script.compileAndReturnError(&error))
        #expect(error == nil)
    }
}

struct HelperStandaloneBuildTests {
    @Test func embeddedHelperDoesNotDependOnBuildDirectoryFrameworks() throws {
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/HelperTools/" + HelperServiceIdentity.helperIdentifier)
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/otool")
        tool.arguments = ["-L", helper.path]
        let output = Pipe()
        tool.standardOutput = output
        try tool.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        tool.waitUntilExit()
        #expect(tool.terminationStatus == 0)
        let dependencies = String(decoding: data, as: UTF8.self).split(separator: "\n").dropFirst()
        #expect(!dependencies.contains { $0.contains("WirePinCore") || $0.contains("/Build/Products/") })
    }
}
