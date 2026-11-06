import Foundation
import WirePinCore

enum HelperTrustError: Error { case invalidBinding, unsafeFilesystem, codeIdentity }

/// The fields consumed from the protected release binding. Every field participates in revocation.
struct HelperTrustBinding: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let bindingID: UUID
    let managedUID: UInt32
    let revision: String
    let app: ExactCodeIdentity
    let helper: ExactCodeIdentity

    init(request: FirstInstallRequest) {
        schemaVersion = 1
        bindingID = request.requestID
        managedUID = request.managedUID
        revision = request.revision
        app = request.app
        helper = request.helper
    }

    static func decode(from data: Data) throws -> Self {
        guard data.count <= 16_384 else { throw HelperTrustError.invalidBinding }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    private enum CodingKeys: String, CodingKey { case schemaVersion, bindingID, managedUID, revision, app, helper }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try fields.decode(Int.self, forKey: .schemaVersion)
        bindingID = try fields.decode(UUID.self, forKey: .bindingID)
        managedUID = try fields.decode(UInt32.self, forKey: .managedUID)
        revision = try fields.decode(String.self, forKey: .revision)
        do {
            app = try fields.decode(ExactCodeIdentity.self, forKey: .app)
            helper = try fields.decode(ExactCodeIdentity.self, forKey: .helper)
        } catch is ExactCodeIdentityError {
            throw HelperTrustError.invalidBinding
        }
        guard schemaVersion == 1, managedUID > 0, managedUID < UInt32.max,
              Self.isHexDigest(revision),
              (try? HelperInstallation(appIdentifier: app.signingIdentifier)) != nil,
              helper.signingIdentifier == HelperServiceIdentity.helperIdentifier else {
            throw HelperTrustError.invalidBinding
        }
    }

    static func isHexDigest(_ value: String) -> Bool {
        value.utf8.count == 40 && value.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }
}
