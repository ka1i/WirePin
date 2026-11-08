import Foundation
import Testing
@testable import WirePinCore

struct ConfigurationProtocolTests {
    @Test(arguments: ["", " ", "name/child", String(repeating: "名", count: 81)])
    func invalidDisplayNamesAreRejectedAtTheWireBoundary(name: String) throws {
        let deadline = try RequestDeadline.after(nanoseconds: 10, from: ContinuousInstant(bootSessionID: UUID(), continuousNanoseconds: 1))
        let request = ConfigurationRequest(requestID: UUID(), deadline: deadline, operation: .importConfiguration(try InterfaceName("wg0"), Data(ConfigurationTestFixtures.minimal.utf8), displayName: try ConfigurationDisplayName("办公室")))
        var object = try #require(JSONSerialization.jsonObject(with: ConfigurationCodec.encodeRequest(request)) as? [String: Any])
        var operation = try #require(object["operation"] as? [String: Any])
        operation["displayName"] = name
        object["operation"] = operation
        #expect(throws: (any Error).self) { try ConfigurationCodec.decodeRequest(JSONSerialization.data(withJSONObject: object)) }
    }

    @Test func importRequestRetainsAnIndependentDisplayName() throws {
        let deadline = try RequestDeadline.after(nanoseconds: 10, from: ContinuousInstant(bootSessionID: UUID(), continuousNanoseconds: 1))
        let request = ConfigurationRequest(requestID: UUID(), deadline: deadline, operation: .importConfiguration(try InterfaceName("hk01"), Data(ConfigurationTestFixtures.minimal.utf8), displayName: try ConfigurationDisplayName("hk01")))
        var object = try #require(JSONSerialization.jsonObject(with: ConfigurationCodec.encodeRequest(request)) as? [String: Any])
        var operation = try #require(object["operation"] as? [String: Any])
        operation["displayName"] = "香港节点"
        object["operation"] = operation
        let decoded = try ConfigurationCodec.decodeRequest(JSONSerialization.data(withJSONObject: object))
        let roundTrip = try #require(JSONSerialization.jsonObject(with: ConfigurationCodec.encodeRequest(decoded)) as? [String: Any])
        let roundTripOperation = try #require(roundTrip["operation"] as? [String: Any])
        #expect(roundTripOperation["displayName"] as? String == "香港节点")
    }

    @Test func interfaceNamesFollowWireGuardRules() throws {
        for name in ["wg0", "Office-1", "home_net", "abcdefghijklmno"] {
            #expect(try InterfaceName(name).value == name)
        }
        for name in ["", "123", "home/wg", "a.conf", "abcdefghijklmnop", "办公室", "utun3", "en0", "LO0", "bridge1", "a b"] {
            #expect(throws: InterfaceNameError.invalid) { try InterfaceName(name) }
        }
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(InterfaceName.self, from: Data("\"../bad\"".utf8))
        }
    }

    @Test func requestsRoundTripAndRejectContradictoryPayloads() throws {
        let name = try InterfaceName("wg0")
        let deadline = try RequestDeadline.after(nanoseconds: 10, from: ContinuousInstant(bootSessionID: UUID(), continuousNanoseconds: 1))
        let request = ConfigurationRequest(requestID: UUID(), deadline: deadline, operation: .importConfiguration(name, Data(ConfigurationTestFixtures.minimal.utf8), displayName: try ConfigurationDisplayName(name.value)))
        #expect(try ConfigurationCodec.decodeRequest(ConfigurationCodec.encodeRequest(request)) == request)
        var object = try #require(JSONSerialization.jsonObject(with: ConfigurationCodec.encodeRequest(request)) as? [String: Any])
        object["operation"] = ["kind": "list", "source": "AA=="]
        #expect(throws: (any Error).self) { try ConfigurationCodec.decodeRequest(JSONSerialization.data(withJSONObject: object)) }
    }

    @Test func recordContainsOnlyPublicSummaryAndRevision() throws {
        let source = Data(ConfigurationTestFixtures.minimal.utf8)
        let record = try StoredConfiguration(interfaceName: InterfaceName("wg0"), source: source)
        let encoded = try JSONEncoder().encode(record)
        let text = String(decoding: encoded, as: UTF8.self)
        #expect(record.peerCount == 1)
        #expect(record.publicKey == ConfigurationTestFixtures.interfacePublicKey)
        #expect(record.revision == ConfigurationRevision.digest(source))
        #expect(!text.contains(ConfigurationTestFixtures.privateKey))
        #expect(!text.contains("PrivateKey"))
        #expect(try JSONDecoder().decode(StoredConfiguration.self, from: encoded) == record)
    }

    @Test(arguments: [-1, ConfigurationLimits.maximumConfigurations, Int.max])
    func invalidListCountsAreRejectedWithoutArithmeticOverflow(_ unavailable: Int) throws {
        let record = try StoredConfiguration(interfaceName: InterfaceName("wg0"), source: Data(ConfigurationTestFixtures.minimal.utf8))
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(ConfigurationList(configurations: [record]))) as? [String: Any])
        object["unavailableCount"] = unavailable
        let data = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(ConfigurationList.self, from: data) }
    }

    @Test func oversizedMessagesAndSourcesAreRejected() throws {
        #expect(throws: (any Error).self) { try ConfigurationCodec.decodeRequest(Data(repeating: 32, count: HelperProtocolLimits.maximumMessageBytes + 1)) }
        let deadline = try RequestDeadline.after(nanoseconds: 10, from: ContinuousInstant(bootSessionID: UUID(), continuousNanoseconds: 1))
        let request = ConfigurationRequest(requestID: UUID(), deadline: deadline, operation: .importConfiguration(try InterfaceName("wg0"), Data(repeating: 32, count: ConfigurationParser.maximumBytes + 1), displayName: try ConfigurationDisplayName("wg0")))
        #expect(throws: (any Error).self) { try ConfigurationCodec.encodeRequest(request) }
    }
}
