import Foundation
import Testing
@testable import WirePinCore

struct HelperMaintenanceTests {
    @Test func maintenanceRoundTripRetainsTheAuthorizedNamespace() throws {
        let context = try FirstInstallRequest(requestID: UUID(), managedUID: 501,
            appPath: "/Applications/WirePin.app",
            app: ExactCodeIdentity(signingIdentifier: "com.ixayda.WirePin.MaintenanceTest", cdhash: String(repeating: "a", count: 40)),
            helper: ExactCodeIdentity(signingIdentifier: HelperServiceIdentity.helperIdentifier, cdhash: String(repeating: "b", count: 40)),
            revision: String(repeating: "c", count: 40))
        for operation in HelperMaintenanceOperation.allCases {
            let request = HelperMaintenanceRequest(operation: operation, authorization: context)
            let decoded = try HelperMaintenanceCodec.decodeRequest(HelperMaintenanceCodec.encodeRequest(request))
            #expect(decoded == request)
            #expect(decoded.authorization.installation.serviceLabel.hasSuffix(".MaintenanceTest"))
        }
    }

    @Test func reportCannotCarryUnboundedOrArbitraryLogText() throws {
        let report = HelperDiagnosticReport(installation: .needsRepair, registration: .absent,
            identityMatches: false, installedRevision: String(repeating: "c", count: 40), events: [.started, .failed])
        let receipt = HelperMaintenanceReceipt(requestID: UUID(), operation: .inspect, outcome: .completed, report: report)
        let data = try HelperMaintenanceCodec.encodeReceipt(receipt)
        #expect(try HelperMaintenanceCodec.decodeReceipt(data) == receipt)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var body = try #require(object["report"] as? [String: Any])
        body["events"] = ["private-key=secret"]
        object["report"] = body
        #expect(throws: HelperProtocolError.invalidRequest) {
            try HelperMaintenanceCodec.decodeReceipt(JSONSerialization.data(withJSONObject: object))
        }
        body["events"] = Array(repeating: "failed", count: 33)
        object["report"] = body
        #expect(throws: HelperProtocolError.invalidRequest) {
            try HelperMaintenanceCodec.decodeReceipt(JSONSerialization.data(withJSONObject: object))
        }
    }

    @Test func requestRejectsUnsupportedSchemaAndOversizedInput() throws {
        #expect(throws: HelperProtocolError.invalidRequest) { try HelperMaintenanceCodec.decodeRequest(Data("{}".utf8)) }
        #expect(throws: HelperProtocolError.messageTooLarge) {
            try HelperMaintenanceCodec.decodeRequest(Data(repeating: 0, count: HelperMaintenanceCodec.maximumBytes + 1))
        }
    }
}
