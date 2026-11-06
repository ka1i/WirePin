import Foundation

public enum HelperServiceIdentity {
    public static let appIdentifier = "com.ixayda.WirePin"
    public static let helperIdentifier = "com.ixayda.WirePin.helper"
    public static let machServiceName = helperIdentifier
}

public enum HelperInstallationError: Error, Equatable, Sendable { case invalidAppIdentifier }

/// Namespaces are product identifiers, never caller-selected filesystem locations.
public struct HelperInstallation: Equatable, Sendable {
    public let appIdentifier: String
    public let serviceLabel: String
    public let helperPath: String
    public let daemonPath: String
    public let bindingDirectoryPath: String
    public let bindingPath: String
    public var stagingDirectoryPath: String { "/Library/PrivilegedHelperTools/." + serviceLabel + ".install" }

    public init(appIdentifier: String) throws {
        let base = HelperServiceIdentity.appIdentifier
        let suffix: String
        if appIdentifier == base {
            suffix = ""
        } else {
            guard appIdentifier.hasPrefix(base + "."), appIdentifier.utf8.count <= 200 else {
                throw HelperInstallationError.invalidAppIdentifier
            }
            suffix = String(appIdentifier.dropFirst(base.count))
            let components = suffix.dropFirst().split(separator: ".", omittingEmptySubsequences: false)
            guard components.allSatisfy({ component in
                !component.isEmpty && component.utf8.count <= 63
                && !["helper", "installer"].contains(component.lowercased())
                && component.utf8.allSatisfy { byte in
                    (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 45
                }
            }) else { throw HelperInstallationError.invalidAppIdentifier }
        }
        self.appIdentifier = appIdentifier
        serviceLabel = HelperServiceIdentity.helperIdentifier + suffix
        helperPath = "/Library/PrivilegedHelperTools/" + serviceLabel
        daemonPath = "/Library/LaunchDaemons/" + serviceLabel + ".plist"
        bindingDirectoryPath = "/Library/Application Support/WirePin" + suffix
        bindingPath = bindingDirectoryPath + "/identity.json"
    }
}
