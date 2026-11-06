import Foundation
import Security

public enum ExactCodeIdentityError: Error, Equatable, Sendable {
    case invalidIdentity, requirementCompilation
}

/// A fixed WirePin product and its exact signed build.
public struct ExactCodeIdentity: Codable, Equatable, Sendable {
    public let signingIdentifier: String
    public let cdhash: String

    public init(signingIdentifier: String, cdhash: String) throws {
        guard (signingIdentifier == HelperServiceIdentity.helperIdentifier || (try? HelperInstallation(appIdentifier: signingIdentifier)) != nil),
              cdhash.utf8.count == 40,
              cdhash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw ExactCodeIdentityError.invalidIdentity
        }
        self.signingIdentifier = signingIdentifier
        self.cdhash = cdhash
    }

    private enum CodingKeys: String, CodingKey { case signingIdentifier, cdhash }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(signingIdentifier: fields.decode(String.self, forKey: .signingIdentifier),
                      cdhash: fields.decode(String.self, forKey: .cdhash))
    }

    public func requirement() throws -> SecRequirement {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(expression as CFString, SecCSFlags(), &requirement) == errSecSuccess,
              let requirement else { throw ExactCodeIdentityError.requirementCompilation }
        return requirement
    }

    /// Compile before handing policy to Foundation, whose setter can raise an ObjC exception.
    public func requirementString() throws -> String {
        _ = try requirement()
        return expression
    }

    private var expression: String {
        "identifier \"\(signingIdentifier)\" and cdhash H\"\(cdhash)\""
    }
}
