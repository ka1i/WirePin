import Foundation
import Security
import Testing
import WirePinCore

@Suite struct ExactCodeIdentityTests {
    private let cdhash = "0123456789abcdef0123456789abcdef01234567"

    @Test(arguments: ["com.ixayda.WirePin", "com.ixayda.WirePin.helper"])
    func constructsAndDecodesFixedProductIdentities(signingIdentifier: String) throws {
        let identity = try ExactCodeIdentity(signingIdentifier: signingIdentifier, cdhash: cdhash)
        let data = try identityJSON(signingIdentifier: signingIdentifier, cdhash: cdhash)
        let decoded = try JSONDecoder().decode(ExactCodeIdentity.self, from: data)
        #expect(identity.signingIdentifier == signingIdentifier)
        #expect(identity.cdhash == cdhash)
        #expect(decoded == identity)
    }

    @Test(arguments: [
        "", "com.example.other", "com.ixayda.wirepin", "com.ixayda.WirePin.Helper",
        "com.ixayda.WirePin\" or true", "com.ixayda.WirePin\\", "com.ixayda.WirePin\u{0}"
    ])
    func rejectsUnknownCaseChangedAndInjectedIdentifiers(signingIdentifier: String) throws {
        #expect(throws: ExactCodeIdentityError.invalidIdentity) {
            try ExactCodeIdentity(signingIdentifier: signingIdentifier, cdhash: cdhash)
        }
        let data = try identityJSON(signingIdentifier: signingIdentifier, cdhash: cdhash)
        #expect(throws: ExactCodeIdentityError.invalidIdentity) {
            try JSONDecoder().decode(ExactCodeIdentity.self, from: data)
        }
    }

    @Test(arguments: [
        "", "0123456789abcdef0123456789abcdef0123456",
        "0123456789abcdef0123456789abcdef012345678",
        "0123456789ABCDEF0123456789ABCDEF01234567",
        "0123456789abcdef0123456789abcdef0123456g",
        "0123456789abcdef0123456789abcdef0123456\"",
        "0123456789abcdef0123456789abcdef0123456\\",
        "0123456789abcdef0123456789abcdef0123456é"
    ])
    func rejectsNoncanonicalAndInjectedHashes(cdhash: String) throws {
        #expect(throws: ExactCodeIdentityError.invalidIdentity) {
            try ExactCodeIdentity(signingIdentifier: "com.ixayda.WirePin.helper", cdhash: cdhash)
        }
        let data = try identityJSON(signingIdentifier: "com.ixayda.WirePin.helper", cdhash: cdhash)
        #expect(throws: ExactCodeIdentityError.invalidIdentity) {
            try JSONDecoder().decode(ExactCodeIdentity.self, from: data)
        }
    }

    @Test func rejectsWronglyTypedHashes() throws {
        for hash: Any in [1, NSNull(), [cdhash], ["value": cdhash]] {
            let data = try JSONSerialization.data(withJSONObject: ["signingIdentifier": "com.ixayda.WirePin.helper", "cdhash": hash])
            #expect(throws: (any Error).self) {
                try JSONDecoder().decode(ExactCodeIdentity.self, from: data)
            }
        }
    }

    @Test(arguments: ["signingIdentifier", "cdhash"])
    func rejectsMissingSecurityFields(field: String) throws {
        var fields: [String: Any] = ["signingIdentifier": "com.ixayda.WirePin.helper", "cdhash": cdhash]
        fields.removeValue(forKey: field)
        let data = try JSONSerialization.data(withJSONObject: fields)
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(ExactCodeIdentity.self, from: data)
        }
    }

    @Test(arguments: ["com.ixayda.WirePin", "com.ixayda.WirePin.helper"])
    func onlyReturnsRequirementStringsThatSecurityCanCompile(signingIdentifier: String) throws {
        let identity = try ExactCodeIdentity(signingIdentifier: signingIdentifier, cdhash: cdhash)
        let requirement = try identity.requirement()
        let expression = try identity.requirementString()
        var compiled: SecRequirement?
        #expect(SecRequirementCreateWithString(expression as CFString, SecCSFlags(), &compiled) == errSecSuccess)
        var originalData: CFData?
        var compiledData: CFData?
        #expect(SecRequirementCopyData(requirement, SecCSFlags(), &originalData) == errSecSuccess)
        #expect(SecRequirementCopyData(try #require(compiled), SecCSFlags(), &compiledData) == errSecSuccess)
        #expect(try #require(originalData) as Data == #require(compiledData) as Data)
        #expect(expression == "identifier \"\(signingIdentifier)\" and cdhash H\"0123456789abcdef0123456789abcdef01234567\"")
    }

    private func identityJSON(signingIdentifier: String, cdhash: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["signingIdentifier": signingIdentifier, "cdhash": cdhash])
    }
}
