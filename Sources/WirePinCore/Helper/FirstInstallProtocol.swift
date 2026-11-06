import Foundation

public enum FirstInstallRequestError: Error, Equatable, Sendable { case invalidRequest }

public struct FirstInstallRequest: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let requestID: UUID
    public let managedUID: UInt32
    public let appPath: String
    public let app: ExactCodeIdentity
    public let helper: ExactCodeIdentity
    public let revision: String

    public var installation: HelperInstallation {
        // Construction and decoding enforce this invariant.
        try! HelperInstallation(appIdentifier: app.signingIdentifier)
    }

    public init(requestID: UUID, managedUID: UInt32, appPath: String,
                app: ExactCodeIdentity, helper: ExactCodeIdentity, revision: String) throws {
        _ = try HelperInstallation(appIdentifier: app.signingIdentifier)
        let pathComponents = appPath.split(separator: "/", omittingEmptySubsequences: false)
        guard managedUID > 0, managedUID < UInt32.max,
              appPath.hasPrefix("/"), appPath.hasSuffix(".app"), appPath.utf8.count <= 4096,
              !appPath.utf8.contains(0),
              pathComponents.dropFirst().allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              helper.signingIdentifier == HelperServiceIdentity.helperIdentifier,
              revision.utf8.count == 40,
              revision.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw FirstInstallRequestError.invalidRequest
        }
        schemaVersion = 1
        self.requestID = requestID
        self.managedUID = managedUID
        self.appPath = appPath
        self.app = app
        self.helper = helper
        self.revision = revision
    }

    private enum CodingKeys: String, CodingKey { case schemaVersion, requestID, managedUID, appPath, app, helper, revision }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard try fields.decode(Int.self, forKey: .schemaVersion) == 1 else { throw FirstInstallRequestError.invalidRequest }
        try self.init(requestID: fields.decode(UUID.self, forKey: .requestID),
                      managedUID: fields.decode(UInt32.self, forKey: .managedUID),
                      appPath: fields.decode(String.self, forKey: .appPath),
                      app: fields.decode(ExactCodeIdentity.self, forKey: .app),
                      helper: fields.decode(ExactCodeIdentity.self, forKey: .helper),
                      revision: fields.decode(String.self, forKey: .revision))
    }
}

public enum FirstInstallOutcome: String, Codable, Sendable {
    case installed, occupied, rejected, failed, rollbackIncomplete
}

public struct FirstInstallReceipt: Codable, Sendable, Equatable {
    public let requestID: UUID
    public let outcome: FirstInstallOutcome

    public init(requestID: UUID, outcome: FirstInstallOutcome) {
        self.requestID = requestID
        self.outcome = outcome
    }
}
