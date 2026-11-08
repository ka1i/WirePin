import Foundation
import Testing
@testable import WirePinCore

@Suite struct HealthProtocolTests {
    let boot = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    let requestID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    let instance = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!

    func requestJSON() -> [String: Any] {
        ["version": ["major": 1, "minor": 0], "requestID": requestID.uuidString,
         "action": "health", "deadline": ["bootSessionID": boot.uuidString, "continuousNanoseconds": 100]]
    }
    func data(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
    @Test func roundTripsRequestAndBothReplyOutcomes() throws {
        let request = HealthRequest(requestID: requestID, deadline: RequestDeadline(bootSessionID: boot, continuousNanoseconds: 100))
        #expect(try HealthCodec.decodeRequest(HealthCodec.encodeRequest(request)) == request)
        for outcome in [HealthOutcome.success(HealthSuccess(helperEffectiveUID: 0)), .failure(.invalidRequest)] {
            let reply = HealthReply(requestID: requestID, serviceInstanceID: instance, sequence: 1, outcome: outcome)
            #expect(try HealthCodec.decodeReply(HealthCodec.encodeReply(reply)) == reply)
        }
    }
    @Test(arguments: ["version", "requestID", "action", "deadline"])
    func rejectsMissingRequestSafetyFields(_ key: String) throws {
        var object = requestJSON()
        object.removeValue(forKey: key)
        #expect(throws: HelperProtocolError.invalidRequest) { try HealthCodec.decodeRequest(data(object)) }
    }
    @Test(arguments: ["bootSessionID", "continuousNanoseconds"])
    func rejectsMissingDeadlineSafetyFields(_ key: String) throws {
        var object = requestJSON()
        var deadline = try #require(object["deadline"] as? [String: Any])
        deadline.removeValue(forKey: key)
        object["deadline"] = deadline
        #expect(throws: HelperProtocolError.invalidRequest) { try HealthCodec.decodeRequest(data(object)) }
    }
    @Test func versionRequiresMajorAllowsMissingMinorAndRejectsUnknownMajor() throws {
        var object = requestJSON()
        object["version"] = ["major": 1]
        #expect(try HealthCodec.decodeRequest(data(object)).version == (try ProtocolVersion(major: 1, minor: 0)))
        object["version"] = ["minor": 0]
        #expect(throws: HelperProtocolError.invalidRequest) { try HealthCodec.decodeRequest(data(object)) }
        object["version"] = ["major": 2]
        #expect(throws: HelperProtocolError.unsupportedVersion) { try HealthCodec.decodeRequest(data(object)) }
        #expect(throws: HelperProtocolError.unsupportedVersion) { try ProtocolVersion(major: 2, minor: 0) }
    }
    @Test func rejectsUnsupportedAction() throws {
        var object = requestJSON()
        object["action"] = "tunnel"
        #expect(throws: HelperProtocolError.unsupportedAction) { try HealthCodec.decodeRequest(data(object)) }
    }
    @Test func allowsExtensionsAtEveryObjectLevel() throws {
        var object = requestJSON()
        object["extension"] = ["nested": "allowed"]
        object["version"] = ["major": 1, "minor": 7, "extension": true]
        object["deadline"] = ["bootSessionID": boot.uuidString, "continuousNanoseconds": 100, "extension": 1]
        let decoded = try HealthCodec.decodeRequest(data(object))
        #expect(decoded.requestID == requestID)
        #expect(decoded.version.minor == 7)
    }
    func replyJSON() -> [String: Any] {
        ["version": ["major": 1], "requestID": requestID.uuidString,
         "serviceInstanceID": instance.uuidString, "sequence": 1,
         "outcome": ["kind": "success", "success": ["helperEffectiveUID": 0]]]
    }
    @Test(arguments: ["version", "serviceInstanceID", "sequence", "outcome"])
    func rejectsMissingReplySafetyFields(_ key: String) throws {
        var object = replyJSON()
        object.removeValue(forKey: key)
        #expect(throws: HelperProtocolError.invalidRequest) { try HealthCodec.decodeReply(data(object)) }
    }
    @Test func rejectsContradictoryMissingUnknownOutcomesAndMissingUID() throws {
        let invalidOutcomes: [[String: Any]] = [
            ["kind": "success", "success": ["helperEffectiveUID": 0], "failure": "invalidRequest"],
            ["kind": "success"], ["kind": "failure"],
            ["kind": "other", "success": ["helperEffectiveUID": 0]],
            ["success": ["helperEffectiveUID": 0]],
            ["kind": "success", "success": [:]],
            ["kind": "failure", "failure": "arbitrary detail"],
            ["kind": "failure", "failure": "invalidRequest", "success": NSNull()]
        ]
        for outcome in invalidOutcomes {
            var object = replyJSON()
            object["outcome"] = outcome
            #expect(throws: HelperProtocolError.invalidRequest) { try HealthCodec.decodeReply(data(object)) }
        }
    }
    @Test func onlyParsingFailuresPermitUnidentifiedRequest() throws {
        var object = replyJSON()
        object.removeValue(forKey: "requestID")
        #expect(throws: HelperProtocolError.invalidRequest) { try HealthCodec.decodeReply(data(object)) }
        object["outcome"] = ["kind": "failure", "failure": "capacityExceeded"]
        #expect(throws: HelperProtocolError.invalidRequest) { try HealthCodec.decodeReply(data(object)) }
        let reply = try HealthReply.parsingFailure(requestID: nil, serviceInstanceID: instance, sequence: 1, code: .invalidRequest)
        #expect(try HealthCodec.decodeReply(HealthCodec.encodeReply(reply)) == reply)
        #expect(throws: HelperProtocolError.invalidRequest) {
            try HealthReply.parsingFailure(requestID: nil, serviceInstanceID: instance, sequence: 1, code: .capacityExceeded)
        }
    }
    @Test func errorsDoNotExposeInput() {
        let secret = "secret-path-signature-body"
        do {
            _ = try HealthCodec.decodeRequest(Data(secret.utf8))
            Issue.record("Malformed request accepted")
        } catch {
            #expect(error as? HelperProtocolError == .invalidRequest)
            #expect(!String(describing: error).contains(secret))
        }
    }
    @Test func checksActualOuterMessageSizeIncludingUnknownDataExtensions() throws {
        var object = requestJSON()
        object["extension"] = ""
        let empty = try data(object)
        object["extension"] = String(repeating: "a", count: 1_048_576 - empty.count)
        let exact = try data(object)
        #expect(exact.count == 1_048_576)
        #expect(try HealthCodec.decodeRequest(exact).requestID == requestID)
        object["extension"] = String(repeating: "a", count: 1_048_577 - empty.count)
        #expect(throws: HelperProtocolError.messageTooLarge) { try HealthCodec.decodeRequest(data(object)) }
        object["extension"] = Data(repeating: 0xff, count: 786_432).base64EncodedString()
        let expanded = try data(object)
        #expect(expanded.count > 1_048_576)
        #expect(throws: HelperProtocolError.messageTooLarge) { try HealthCodec.decodeRequest(expanded) }
    }
    @Test func replyDecodeAlsoChecksOuterSize() throws {
        var object = replyJSON()
        object["extension"] = String(repeating: "a", count: 1_048_576)
        #expect(throws: HelperProtocolError.messageTooLarge) { try HealthCodec.decodeReply(data(object)) }
    }
}
