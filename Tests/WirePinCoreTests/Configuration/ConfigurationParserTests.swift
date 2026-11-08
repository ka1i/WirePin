import Foundation
import Testing
@testable import WirePinCore

@Suite struct ConfigurationParserTests {
    private typealias F = ConfigurationTestFixtures

    @Test func rejectsUnsetPrivateKey() {
        let unsetKey = Data(repeating: 0, count: 32).base64EncodedString()
        let source = F.minimal.replacingOccurrences(of: F.privateKey, with: unsetKey)
        expectFailure(Data(source.utf8),
                      .invalidValue, .line(2), section: .interface, field: .privateKey)
    }

    @Test func parsesMinimalInputWithoutInventingDefaults() throws {
        let parsed = try parse(F.minimal)
        #expect(parsed.interface.privateKey.base64EncodedString == F.privateKey)
        #expect(parsed.interface.addresses.isEmpty)
        #expect(parsed.interface.dns.isEmpty)
        #expect(parsed.interface.listenPort == nil)
        #expect(parsed.interface.mtu == nil)
        let peer = try #require(parsed.peers.first)
        #expect(peer.publicKey.base64EncodedString == F.peerKey())
        #expect(peer.allowedIPs.isEmpty)
        #expect(peer.endpoint == nil)
        #expect(peer.presharedKey == nil)
        #expect(peer.persistentKeepalive == nil)
        #expect(parsed.summary.interfacePublicKey.base64EncodedString == F.interfacePublicKey)
    }

    @Test func parsesEverySupportedFieldAndMergesListsInSourceOrder() throws {
        let parsed = try parse("""
        # only names are case-insensitive
        [iNtErFaCe] # comment
        pRiVaTeKeY = \(F.privateKey)
        Address = 10.0.0.2/24, 2001:db8::2/64
        address = 192.0.2.1
        DNS = 1.1.1.1
        dns = 2001:4860:4860::8888
        ListenPort = 00000
        MTU = 1420
        [PEER]
        PublicKey = \(F.peerKey())
        PresharedKey = \(F.presharedKey)
        AllowedIPs = 10.0.0.99/24, ::/0
        allowedips = 192.0.2.1/32
        Endpoint = wg.Example.com.:51820
        PersistentKeepalive = 00025
        """)
        #expect(parsed.interface.addresses.map(\.address.stringRepresentation) == ["10.0.0.2", "2001:db8::2", "192.0.2.1"])
        #expect(parsed.interface.addresses.map(\.prefixLength) == [24, 64, 32])
        #expect(parsed.interface.dns.map(\.stringRepresentation) == ["1.1.1.1", "2001:4860:4860::8888"])
        #expect(parsed.interface.listenPort == 0)
        #expect(parsed.interface.mtu == 1420)
        let peer = try #require(parsed.peers.first)
        #expect(peer.presharedKey?.base64EncodedString == F.presharedKey)
        #expect(peer.allowedIPs.map(\.networkAddress.stringRepresentation) == ["10.0.0.0", "::", "192.0.2.1"])
        #expect(peer.endpoint?.host == "wg.Example.com.")
        #expect(peer.persistentKeepalive == 25)
        #expect(parsed.summary.peers.first?.publicKey.base64EncodedString == F.peerKey())
        #expect(parsed.summary.peers.first?.endpoint?.host == "wg.Example.com.")
    }

    @Test func supportsInterfaceAfterPeersWithoutReorderingPeerIdentity() throws {
        let parsed = try parse(F.peer(1) + "\n" + F.interface + "\n" + F.peer(2))
        #expect(parsed.peers.map(\.publicKey.base64EncodedString) == [F.peerKey(1), F.peerKey(2)])
    }

    @Test func enforcesOriginalByteLimitIncludingCommentsAndBOM() throws {
        let prefix = Data(("\u{feff}" + F.minimal + "\r\n#").utf8)
        var exact = prefix
        exact.append(Data(repeating: 0x61, count: 262_144 - prefix.count))
        #expect(try ConfigurationParser.parse(exact).peers.count == 1)
        exact.append(0x61)
        expectFailure(exact, .inputTooLarge, .document)
        let unicode = Data((F.minimal + "\n#" + String(repeating: "界", count: 90_000)).utf8)
        expectFailure(unicode, .inputTooLarge, .document)
    }

    @Test(arguments: [1, 64])
    func acceptsPeerCountBounds(_ count: Int) throws {
        let text = ([F.interface] + (1...count).map { F.peer($0) }).joined(separator: "\n")
        #expect(try parse(text).peers.count == count)
    }

    @Test func rejectsMissingAndExcessPeers() {
        expectFailure(Data(F.interface.utf8), .invalidPeerCount, .document)
        let text = ([F.interface] + (1...65).map { F.peer($0) }).joined(separator: "\n")
        expectFailure(Data(text.utf8), .invalidPeerCount, .line(131), section: .peer(65))
    }

    @Test(arguments: ["\n", "\r\n", "\r"])
    func preservesPhysicalLinePositions(_ newline: String) throws {
        let lines = ["[Interface]", "PrivateKey = \(F.privateKey)", "# comment", "[Peer]", "PublicKey = \(F.peerKey())", "AllowedIPs = 10.0.0.0/24, invalid"]
        let bytes = Data(("\u{feff}" + lines.joined(separator: newline)).utf8)
        expectFailure(bytes, .invalidValue, .line(6), section: .peer(1), field: .allowedIPs)
        let valid = lines.dropLast().joined(separator: newline)
        #expect(try parse("\u{feff}" + valid).peers.count == 1)
        expectFailure(Data((valid + newline + "# NUL\0hidden").utf8), .containsNUL, .line(6))
    }

    @Test func rejectsInvalidEncodingRepeatedBOMAndUnicodeSyntaxWhitespace() {
        expectFailure(Data([0xff, 0xfe]), .invalidEncoding, .document)
        expectFailure(Data(), .missingInterface, .document)
        expectFailure(Data(("\u{feff}\u{feff}" + F.minimal).utf8), .invalidSyntax, .line(1))
        expectFailure(Data(("\u{a0}" + F.minimal).utf8), .invalidSyntax, .line(1))
        expectFailure(Data(("[Interface]\u{2028}PrivateKey = " + F.privateKey).utf8), .invalidSyntax, .line(1))
        expectFailure(Data(("[Interface]\nPrivateKey = " + F.privateKey).utf8), .unsupportedField, .line(2), section: .interface)
    }

    @Test func reportsStructureAndRequiredFieldsAtTheirSource() {
        expectFailure(Data("PrivateKey=x".utf8), .invalidSyntax, .line(1))
        expectFailure(Data("[Unknown]".utf8), .unsupportedSection, .line(1))
        expectFailure(Data("[Interface ]".utf8), .unsupportedSection, .line(1))
        expectFailure(Data(F.peer().utf8), .missingInterface, .document)
        expectFailure(Data((F.interface + "\n[Interface]").utf8), .multipleInterfaces, .line(3), section: .interface)
        expectFailure(Data(("[Interface]\n" + F.peer()).utf8), .missingRequiredField, .line(1), section: .interface, field: .privateKey)
        expectFailure(Data((F.interface + "\n[Peer]").utf8), .missingRequiredField, .line(3), section: .peer(1), field: .publicKey)
        expectFailure(Data((F.interface + "\nno equals").utf8), .invalidSyntax, .line(3), section: .interface)
        expectFailure(Data((F.interface + "\n= value").utf8), .invalidSyntax, .line(3), section: .interface)
        expectFailure(Data((F.interface + "\n; comment").utf8), .invalidSyntax, .line(3), section: .interface)
    }

    @Test(arguments: ["PreUp", "PostUp", "PreDown", "PostDown", "SaveConfig", "FwMark", "Table", "unknown"])
    func rejectsAllUnsupportedFields(_ field: String) {
        expectFailure(Data((F.interface + "\n\(field) = hidden\n" + F.peer()).utf8), .unsupportedField, .line(3), section: .interface)
        expectFailure(Data((F.minimal + "\n\(field) = hidden").utf8), .unsupportedField, .line(5), section: .peer(1))
    }

    @Test(arguments: ["PrivateKey", "ListenPort", "MTU", "PublicKey", "PresharedKey", "Endpoint", "PersistentKeepalive"])
    func rejectsDuplicateSingleFieldsBeforeInspectingSecondValue(_ name: String) {
        let value: String
        let isInterface = ["PrivateKey", "ListenPort", "MTU"].contains(name)
        switch name {
        case "PrivateKey": value = F.privateKey
        case "PublicKey": value = F.peerKey()
        case "PresharedKey": value = F.presharedKey
        case "Endpoint": value = "example.com:1"
        default: value = "1"
        }
        let text: String
        let line: Int
        if name == "PrivateKey" { text = F.interface + "\nprivatekey = invalid"; line = 3 }
        else if name == "PublicKey" { text = F.minimal + "\npublickey = invalid"; line = 5 }
        else {
            text = (isInterface ? F.interface : F.minimal) + "\n\(name) = \(value)\n\(name.lowercased()) = invalid"
            line = isInterface ? 4 : 6
        }
        let field = ConfigurationParseError.Field.allCases.first { $0.rawValue == name }!
        expectFailure(Data(text.utf8), .duplicateField, .line(line), section: isInterface ? .interface : .peer(1), field: field)
    }

    @Test(arguments: ["", ",", "10.0.0.1/24,", ",10.0.0.1/24", "10.0.0.1/24,,10.0.0.2/24"])
    func rejectsEmptyListItems(_ value: String) {
        expectFailure(Data((F.interface + "\nAddress=\(value)\n" + F.peer()).utf8), .invalidValue, .line(3), section: .interface, field: .address)
        expectFailure(Data((F.minimal + "\nAllowedIPs=\(value)").utf8), .invalidValue, .line(5), section: .peer(1), field: .allowedIPs)
    }

    @Test(arguments: ["0", "65535", "00000"])
    func acceptsPortAndKeepaliveBounds(_ value: String) throws {
        let parsed = try parse(F.interface + "\nListenPort=\(value)\n" + F.peer(fields: "PersistentKeepalive=\(value)"))
        #expect(parsed.interface.listenPort == UInt16(value))
        #expect(parsed.peers.first?.persistentKeepalive == UInt16(value))
    }

    @Test(arguments: ["1", "65535"])
    func parsesMTUExpressionWithoutClaimingSystemApplicability(_ value: String) throws {
        #expect(try parse(F.interface + "\nMTU=\(value)\n" + F.peer()).interface.mtu == UInt16(value))
    }

    @Test(arguments: ["-1", "+1", "1.0", "1 0", "65536", "999999999999999999999999999999", "１"])
    func rejectsInvalidNumericExpressions(_ value: String) {
        expectFailure(Data((F.interface + "\nListenPort=\(value)\n" + F.peer()).utf8), .invalidValue, .line(3), section: .interface, field: .listenPort)
        expectFailure(Data((F.interface + "\nMTU=\(value)\n" + F.peer()).utf8), .invalidValue, .line(3), section: .interface, field: .mtu)
        expectFailure(Data((F.minimal + "\nPersistentKeepalive=\(value)").utf8), .invalidValue, .line(5), section: .peer(1), field: .persistentKeepalive)
    }

    @Test func rejectsZeroMTUAndNonIPDNS() {
        expectFailure(Data((F.interface + "\nMTU=0\n" + F.peer()).utf8), .invalidValue, .line(3), section: .interface, field: .mtu)
        expectFailure(Data((F.interface + "\nDNS=example.com\n" + F.peer()).utf8), .invalidValue, .line(3), section: .interface, field: .dns)
    }

    @Test func rejectsDuplicatePeersByPublicKey() {
        expectFailure(Data((F.minimal + "\n" + F.peer()).utf8), .duplicatePeerKey, .line(6), section: .peer(2), field: .publicKey)
    }

    @Test(arguments: [("10.0.0.1/24", "10.0.0.99/24"), ("2001:0db8::1/64", "2001:db8::99/64"), ("10.0.0.1/0", "192.0.2.1/0")])
    func rejectsEquivalentNetworksAcrossPeers(_ first: String, _ second: String) {
        let text = F.interface + "\n" + F.peer(1, fields: "AllowedIPs=\(first)") + "\n" + F.peer(2, fields: "AllowedIPs=192.0.2.1/32\nAllowedIPs=\(second)")
        expectFailure(Data(text.utf8), .conflictingNetwork, .line(9), section: .peer(2), field: .allowedIPs)
    }

    @Test func permitsDifferentPrefixLengthsAndSamePeerDuplicates() throws {
        let text = F.interface + "\n" + F.peer(1, fields: "AllowedIPs=10.0.0.1/24,10.0.0.99/24") + "\n" + F.peer(2, fields: "AllowedIPs=10.0.0.1/16,::ffff:10.0.0.1/128")
        #expect(try parse(text).peers.map(\.allowedIPs.count) == [2, 2])
    }

    @Test func errorPriorityFollowsSinglePassSectionCompletion() {
        expectFailure(Data("[Interface]\n[Peer]\nPublicKey=invalid".utf8), .missingRequiredField, .line(1), section: .interface, field: .privateKey)
        expectFailure(Data("[Interface]\nPrivateKey=invalid\nUnknown=hidden".utf8), .invalidValue, .line(2), section: .interface, field: .privateKey)
        expectFailure(Data("[Interface]\n[Unknown]".utf8), .unsupportedSection, .line(2))
    }

    @Test func summariesAndDiagnosticsNeverCarrySecretInput() throws {
        let parsed = try parse(F.interface + "\n" + F.peer(fields: "PresharedKey=\(F.presharedKey)\nEndpoint=example.com:1"))
        let summaryText = String(reflecting: parsed.summary)
        for secret in [F.privateKey, F.presharedKey, "PrivateKey", "PresharedKey"] { #expect(!summaryText.contains(secret)) }
        let sentinel = "secret-sentinel-never-include"
        for text in ["[\(sentinel)]", "[Interface]\n\(sentinel)=x", "[Interface]\nPrivateKey=\(sentinel)", F.minimal + "\nPresharedKey=\(sentinel)", F.interface + "\n# \(sentinel)\nUnknown=\(sentinel)"] {
            do {
                _ = try parse(text)
                Issue.record("Secret-bearing invalid configuration accepted")
            } catch let error as ConfigurationParseError {
                #expect(!String(describing: error).contains(sentinel))
                #expect(!String(reflecting: error).contains(sentinel))
            }
        }
    }

    @Test func recognizesASCIICommentMarkerBeforeCombiningScalars() throws {
        let text = F.interface + "#\u{301} hidden comment\n" + F.peer()
        #expect(try parse(text).peers.count == 1)
        expectFailure(Data(("[Interface]\nPrivateKey=\u{301}" + F.privateKey).utf8), .invalidValue, .line(2), section: .interface, field: .privateKey)
    }

    @Test func mergesManyRepeatedListLinesWithinInputLimit() throws {
        let text = F.minimal + String(repeating: "\nAllowedIPs=10.0.0.1/24", count: 10_000)
        #expect(text.utf8.count < 262_144)
        let peer = try #require(parse(text).peers.first)
        #expect(peer.allowedIPs.count == 10_000)
        #expect(peer.allowedIPs.first?.networkAddress.stringRepresentation == "10.0.0.0")
        #expect(peer.allowedIPs.last?.prefixLength == 24)
    }

    @Test func fieldRangesStillReferToOriginalUTF8BytesAcrossMixedNewlines() throws {
        let text = "\u{feff}# 注释\r\n[Interface]\rPrivateKey=\(F.privateKey)\nAddress=10.0.0.1/24, ::1/128\r\n[Peer]\nPublicKey=\(F.peerKey())"
        let source = Data(text.utf8)
        let fields = try ConfigurationParser.fieldLocations(in: source)
        #expect(fields.map(\.field) == [.privateKey, .address, .address, .publicKey])
        #expect(fields.map { String(decoding: source[$0.range], as: UTF8.self) } == [F.privateKey, "10.0.0.1/24", "::1/128", F.peerKey()])
    }

    private func parse(_ text: String) throws -> ParsedConfiguration { try ConfigurationParser.parse(Data(text.utf8)) }

    private func expectFailure(_ source: Data, _ code: ConfigurationParseError.Code, _ location: ConfigurationParseError.Location,
                               section: ConfigurationParseError.Section? = nil, field: ConfigurationParseError.Field? = nil,
                               sourceLocation: SourceLocation = #_sourceLocation) {
        do {
            _ = try ConfigurationParser.parse(source)
            Issue.record("Invalid configuration accepted", sourceLocation: sourceLocation)
        } catch let error as ConfigurationParseError {
            #expect(error.code == code, sourceLocation: sourceLocation)
            #expect(error.location == location, sourceLocation: sourceLocation)
            #expect(error.section == section, sourceLocation: sourceLocation)
            #expect(error.field == field, sourceLocation: sourceLocation)
        } catch { Issue.record("Unexpected error type", sourceLocation: sourceLocation) }
    }
}
