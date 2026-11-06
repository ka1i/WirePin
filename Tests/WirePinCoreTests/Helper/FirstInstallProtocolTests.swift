import Foundation
import Testing
import WirePinCore

@Suite struct FirstInstallProtocolTests {
    @Test func derivesOnlyFixedNamespacePaths() throws {
        let standard = try HelperInstallation(appIdentifier: "com.ixayda.WirePin")
        #expect(standard.serviceLabel == "com.ixayda.WirePin.helper")
        #expect(standard.helperPath == "/Library/PrivilegedHelperTools/com.ixayda.WirePin.helper")
        #expect(standard.daemonPath == "/Library/LaunchDaemons/com.ixayda.WirePin.helper.plist")
        #expect(standard.bindingDirectoryPath == "/Library/Application Support/WirePin")
        #expect(standard.bindingPath == "/Library/Application Support/WirePin/identity.json")
        let test = try HelperInstallation(appIdentifier: "com.ixayda.WirePin.test-A.run1")
        #expect(test.appIdentifier == "com.ixayda.WirePin.test-A.run1")
        #expect(test.serviceLabel == "com.ixayda.WirePin.helper.test-A.run1")
        #expect(test.bindingDirectoryPath == "/Library/Application Support/WirePin.test-A.run1")
    }

    @Test(arguments: ["", "com.other.WirePin", "com.ixayda.WirePin.", "com.ixayda.WirePin..test", "com.ixayda.WirePin../escape", "com.ixayda.WirePin.tést", "com.ixayda.WirePin.test_1", "com.ixayda.WirePin.helper", "com.ixayda.WirePin.Helper", "com.ixayda.WirePin.test.INSTALLER", "com.ixayda.WirePin." + String(repeating: "a", count: 64), "com.ixayda.WirePin." + String(repeating: "abc.", count: 60) + "x"])
    func rejectsUnsafeOrUnboundedNamespaces(_ identifier: String) {
        #expect(throws: (any Error).self) { try HelperInstallation(appIdentifier: identifier) }
    }

    @Test func roundTripsPinnedRequestAndReceipt() throws {
        let request = try request()
        #expect(try JSONDecoder().decode(FirstInstallRequest.self, from: JSONEncoder().encode(request)) == request)
        #expect(request.schemaVersion == 1)
        #expect(request.installation.serviceLabel == "com.ixayda.WirePin.helper.integration")
        for outcome in [FirstInstallOutcome.installed, .occupied, .rejected, .failed, .rollbackIncomplete] {
            let receipt = FirstInstallReceipt(requestID: request.requestID, outcome: outcome)
            #expect(try JSONDecoder().decode(FirstInstallReceipt.self, from: JSONEncoder().encode(receipt)) == receipt)
        }
    }

    @Test func rejectsInvalidFieldsInInitializerAndDecoder() throws {
        let valid = try request()
        let invalid: [(String, Any)] = [
            ("schemaVersion", 2), ("managedUID", 0), ("managedUID", UInt32.max),
            ("revision", "abc"), ("revision", String(repeating: "A", count: 40)),
            ("appPath", "relative.app"), ("appPath", "/Applications/../WirePin.app"),
            ("appPath", "/Applications//WirePin.app"), ("appPath", "/Applications/WirePin.app/"),
            ("appPath", "/Applications/WirePin"), ("appPath", "/Applications/Wire\u{0}Pin.app"),
            ("app", ["signingIdentifier": "com.ixayda.WirePin.helper", "cdhash": String(repeating: "a", count: 40)]),
            ("helper", ["signingIdentifier": "com.ixayda.WirePin.integration", "cdhash": String(repeating: "a", count: 40)])
        ]
        for (key, value) in invalid {
            var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(valid)) as? [String: Any])
            object[key] = value
            let data = try JSONSerialization.data(withJSONObject: object)
            #expect(throws: (any Error).self) { try JSONDecoder().decode(FirstInstallRequest.self, from: data) }
        }
        #expect(throws: (any Error).self) { try request(uid: 0) }
        #expect(throws: (any Error).self) { try request(path: "relative.app") }
        #expect(throws: (any Error).self) { try request(revision: "main") }
    }

    private func request(uid: UInt32 = 501, path: String = "/Applications/Wire Pin.app", revision: String = String(repeating: "a", count: 40)) throws -> FirstInstallRequest {
        try FirstInstallRequest(requestID: UUID(), managedUID: uid, appPath: path,
                                app: ExactCodeIdentity(signingIdentifier: "com.ixayda.WirePin.integration", cdhash: String(repeating: "b", count: 40)),
                                helper: ExactCodeIdentity(signingIdentifier: "com.ixayda.WirePin.helper", cdhash: String(repeating: "c", count: 40)), revision: revision)
    }
}
