import Foundation
import Testing
@testable import WirePinCore

struct ConfigurationManagementProtocolTests {
    @Test func rawSourceRoundTripsMalformedUTF8ConfigurationWithoutBecomingExecutable() throws {
        let name = try InterfaceName("wg0")
        let bytes = Data("[Interface]\nPrivateKey = broken\n".utf8)
        let source = try ConfigurationSource(interfaceName: name, source: bytes)
        #expect(source.source == bytes)
        #expect(source.revision == ConfigurationRevision.digest(bytes))
        #expect(try JSONDecoder().decode(ConfigurationSource.self, from: JSONEncoder().encode(source)) == source)
        #expect(throws: ConfigurationParseError.self) { try StoredConfiguration(interfaceName: name, source: bytes) }
        #expect(throws: ConfigurationParseError.self) { try ConfigurationDetails(interfaceName: name, source: bytes) }
    }

    @Test func detailsContainCompletePublicDataWithoutSecrets() throws {
        let privateKey = ConfigurationTestFixtures.privateKey
        let presharedKey = "AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI="
        let source = Data("""
        [Interface]
        PrivateKey = \(privateKey)
        Address = 10.0.0.1/24, fd00::1/64
        DNS = 1.1.1.1, 2606:4700:4700::1111
        ListenPort = 51820
        MTU = 1420
        [Peer]
        PublicKey = AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=
        PresharedKey = \(presharedKey)
        Endpoint = example.com:51820
        AllowedIPs = 0.0.0.0/0, ::/0
        PersistentKeepalive = 25
        """.utf8)
        let details = try ConfigurationDetails(interfaceName: InterfaceName("wg0"), source: source)
        #expect(details.addresses == ["10.0.0.1/24", "fd00::1/64"])
        #expect(details.dns == ["1.1.1.1", "2606:4700:4700::1111"])
        #expect(details.listenPort == 51820)
        #expect(details.mtu == 1420)
        #expect(details.peers.first?.endpoint == "example.com:51820")
        #expect(details.peers.first?.allowedIPs == ["0.0.0.0/0", "::/0"])
        #expect(details.peers.first?.persistentKeepalive == 25)
        let encoded = try JSONEncoder().encode(details)
        #expect(!String(decoding: encoded, as: UTF8.self).contains(presharedKey))
        #expect(!String(decoding: encoded, as: UTF8.self).contains(privateKey))
        #expect(try JSONDecoder().decode(ConfigurationDetails.self, from: encoded) == details)
    }

    @Test func operationsRoundTripAndRejectInvalidRevisions() throws {
        let name = try InterfaceName("wg0")
        let revision = String(repeating: "a", count: 64)
        let source = Data(ConfigurationTestFixtures.minimal.utf8)
        for operation: ConfigurationOperation in [.details(name), .readSource(name), .rename(name, displayName: try ConfigurationDisplayName("Office"), expectedRevision: revision), .save(name, source: source, expectedRevision: revision), .delete(name, expectedRevision: revision)] {
            let data = try JSONEncoder().encode(operation)
            #expect(try JSONDecoder().decode(ConfigurationOperation.self, from: data) == operation)
        }
        for revision in ["", "../x", String(repeating: "z", count: 64)] {
            #expect(throws: (any Error).self) {
                try JSONEncoder().encode(ConfigurationOperation.delete(name, expectedRevision: revision))
            }
        }
    }
}

extension ConfigurationManagementProtocolTests {
    @Test func rawSourceRejectsInvalidEncodingOversizeAndForgedRevision() throws {
        let name = try InterfaceName("wg0")
        #expect(throws: ConfigurationParseError.self) { try ConfigurationSource(interfaceName: name, source: Data([0xff])) }
        #expect(throws: HelperProtocolError.messageTooLarge) {
            try ConfigurationSource(interfaceName: name, source: Data(repeating: 65, count: ConfigurationParser.maximumBytes + 1))
        }
        let source = try ConfigurationSource(interfaceName: name, source: Data("malformed".utf8))
        var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(source)) as? [String: Any])
        fields["revision"] = String(repeating: "a", count: 64)
        #expect(throws: HelperProtocolError.invalidRequest) {
            try JSONDecoder().decode(ConfigurationSource.self, from: JSONSerialization.data(withJSONObject: fields))
        }
    }

    @Test func repairReferencesRoundTripAndRejectMismatchedFilesOrFailures() throws {
        let reference = try ConfigurationReference(interfaceName: InterfaceName("wg0"), displayName: ConfigurationDisplayName("Office"), revision: String(repeating: "a", count: 64))
        let row = try UnavailableConfiguration(fileName: "wg0.conf", failure: .invalidConfiguration, repairReference: reference)
        let list = ConfigurationList(configurations: [], unavailableConfigurations: [row])
        #expect(try JSONDecoder().decode(ConfigurationList.self, from: JSONEncoder().encode(list)) == list)
        for (file, failure): (String, ConfigurationFailureCode) in [("other.conf", .invalidConfiguration), ("wg0.CONF", .invalidConfiguration), ("wg0.conf", .storageUnavailable)] {
            #expect(throws: HelperProtocolError.invalidRequest) { try UnavailableConfiguration(fileName: file, failure: failure, repairReference: reference) }
        }
        #expect(throws: HelperProtocolError.invalidRequest) { try ConfigurationReference(interfaceName: InterfaceName("wg0"), revision: "forged") }
        var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(list)) as? [String: Any])
        fields["unavailableCount"] = 0
        #expect(throws: HelperProtocolError.invalidRequest) {
            try JSONDecoder().decode(ConfigurationList.self, from: JSONSerialization.data(withJSONObject: fields))
        }
    }

    @Test func outcomesRoundTripAndRejectContradictoryPayloads() throws {
        let name = try InterfaceName("wg0")
        let source = Data(ConfigurationTestFixtures.minimal.utf8)
        let record = try StoredConfiguration(interfaceName: name, source: source)
        let outcomes: [ConfigurationOutcome] = [
            .source(try ConfigurationSource(interfaceName: name, source: source)),
            .details(try ConfigurationDetails(interfaceName: name, source: source)),
            .renamed(record), .saved(record), .deleted(name)
        ]
        for outcome in outcomes {
            let data = try JSONEncoder().encode(outcome)
            #expect(try JSONDecoder().decode(ConfigurationOutcome.self, from: data) == outcome)
            var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            object["failure"] = "storageUnavailable"
            #expect(throws: (any Error).self) {
                try JSONDecoder().decode(ConfigurationOutcome.self, from: JSONSerialization.data(withJSONObject: object))
            }
        }
    }
}
