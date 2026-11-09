import Foundation
import Security
import WirePinCore

actor HelperInstaller {
    static let shared = HelperInstaller()
    private var busy = false

    func maintain(_ operation: HelperMaintenanceOperation) async throws -> HelperMaintenanceReceipt {
        guard !busy else { throw HelperInstallError.busy }
        busy = true
        defer { busy = false }
        try Task.checkCancellation()
        let prepared = try Self.prepare()
        let request = HelperMaintenanceRequest(operation: operation, authorization: prepared.request)
        let source = try HelperInstallBootstrap.script(helperURL: prepared.helper, maintenance: request)
        try Task.checkCancellation()
        let output = try await HelperInstallBootstrap.authorize(source)
        return try HelperInstallBootstrap.decodeMaintenanceReceipt(output, request: request)
    }

    static func prepare() throws -> (helper: URL, request: FirstInstallRequest) {
        do {
            let bundle = Bundle.main
            let appURL = bundle.bundleURL.resolvingSymlinksInPath()
            var running: SecCode?
            guard SecCodeCopySelf(SecCSFlags(), &running) == errSecSuccess, let running else {
                throw HelperInstallError.invalidBundle
            }
            var staticCode: SecStaticCode?
            guard SecCodeCopyStaticCode(running, SecCSFlags(), &staticCode) == errSecSuccess, let staticCode else {
                throw HelperInstallError.invalidBundle
            }
            let app = try identity(staticCode)
            guard app.signingIdentifier == bundle.bundleIdentifier,
                  SecCodeCheckValidity(running, SecCSFlags(), try app.requirement()) == errSecSuccess else {
                throw HelperInstallError.invalidBundle
            }
            try verify(appURL, against: app)
            let helperURL = appURL.appendingPathComponent("Contents/Library/HelperTools/" + HelperServiceIdentity.helperIdentifier)
            let helper = try ExactCodeIdentity(signingIdentifier: HelperServiceIdentity.helperIdentifier, cdhash: BuiltHelperIdentity.cdhash)
            try verify(helperURL, against: helper)
            guard let revisionURL = bundle.url(forResource: "FullGitRevision", withExtension: "txt") else {
                throw HelperInstallError.invalidBundle
            }
            let revision = try String(contentsOf: revisionURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            let request = try FirstInstallRequest(requestID: UUID(), managedUID: getuid(), appPath: appURL.path,
                                                  app: app, helper: helper, revision: revision)
            return (helperURL, request)
        } catch { throw HelperInstallError.invalidBundle }
    }

    private static func identity(_ code: SecStaticCode) throws -> ExactCodeIdentity {
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let fields = information as? [String: Any],
              let identifier = fields[kSecCodeInfoIdentifier as String] as? String,
              let hash = fields[kSecCodeInfoUnique as String] as? Data else { throw HelperInstallError.invalidBundle }
        return try ExactCodeIdentity(signingIdentifier: identifier, cdhash: hash.map { String(format: "%02x", $0) }.joined())
    }

    private static func verify(_ url: URL, against expected: ExactCodeIdentity) throws {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(), &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode), try expected.requirement()) == errSecSuccess else {
            throw HelperInstallError.invalidBundle
        }
    }
}
