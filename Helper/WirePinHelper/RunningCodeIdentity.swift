import CoreFoundation
import Darwin
import Foundation
import Security
import WirePinCore

enum RunningCodeIdentity {
    struct Snapshot: Sendable {
        let signingIdentifier: String
        let cdhash: String
        let hardenedRuntime: Bool
        let getTaskAllow: Bool
    }

    static func validateSelf(against binding: HelperTrustBinding) throws {
        try validateSelf(against: binding.helper)
    }

    static func validateSelf(against expected: ExactCodeIdentity) throws {
        var code: SecCode?
        guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess, let code else { throw HelperTrustError.codeIdentity }
        try validate(code: code, against: expected)
    }

    static func executablePath() throws -> String {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var path: CFURL?
        guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopyPath(staticCode, SecCSFlags(), &path) == errSecSuccess, let path else { throw HelperTrustError.codeIdentity }
        return (path as URL).path
    }

    static func validateStatic(path: String, against expected: ExactCodeIdentity) throws {
        _ = try validatedStaticCode(path: path, expected: expected)
    }

    /// Read only the sealed revision, never install material supplied by the writable app tree.
    static func validateSourceApp(_ request: FirstInstallRequest) throws {
        _ = try validatedStaticCode(path: request.appPath, expected: request.app)
        let root = open(request.appPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard root >= 0 else { throw HelperTrustError.codeIdentity }
        var descriptors = [root]
        defer { for descriptor in descriptors.reversed() { close(descriptor) } }
        for name in ["Contents", "Resources"] {
            let child = openat(descriptors.last!, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard child >= 0 else { throw HelperTrustError.codeIdentity }
            descriptors.append(child)
        }
        let file = openat(descriptors.last!, "FullGitRevision.txt", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard file >= 0 else { throw HelperTrustError.codeIdentity }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 40, info.st_size <= 128 else {
            throw HelperTrustError.codeIdentity
        }
        var data = Data()
        let directorySnapshots = try descriptors.map { descriptor -> stat in
            var snapshot = stat()
            guard fstat(descriptor, &snapshot) == 0 else { throw HelperTrustError.codeIdentity }
            return snapshot
        }
        var bytes = [UInt8](repeating: 0, count: 129)
        while data.count <= 128 {
            let count = Darwin.read(file, &bytes, bytes.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw HelperTrustError.codeIdentity }
            if count == 0 { break }
            data.append(contentsOf: bytes.prefix(count))
        }
        guard data.count == info.st_size,
              String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == request.revision else {
            throw HelperTrustError.codeIdentity
        }
        // Use a fresh Security object, then prove the read descriptors still name those resources.
        _ = try validatedStaticCode(path: request.appPath, expected: request.app)
        var current = stat()
        guard fstat(file, &current) == 0, sameSourceSnapshot(info, current),
              fstatat(descriptors.last!, "FullGitRevision.txt", &current, AT_SYMLINK_NOFOLLOW) == 0,
              sameSourceSnapshot(info, current) else { throw HelperTrustError.codeIdentity }
        for (index, name) in [request.appPath, "Contents", "Resources"].enumerated() {
            let parent = index == 0 ? AT_FDCWD : descriptors[index - 1]
            guard fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  sameSourceSnapshot(directorySnapshots[index], current) else { throw HelperTrustError.codeIdentity }
        }
    }

    private static func validatedStaticCode(path: String, expected: ExactCodeIdentity) throws -> SecStaticCode {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, SecCSFlags(), &code) == errSecSuccess,
              let code else { throw HelperTrustError.codeIdentity }
        try checkStatic(code, expected: expected)
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let fields = information as? [String: Any],
              let identifier = fields[kSecCodeInfoIdentifier as String] as? String,
              let hash = fields[kSecCodeInfoUnique as String] as? Data,
              identifier == expected.signingIdentifier,
              hash.map({ String(format: "%02x", $0) }).joined() == expected.cdhash else { throw HelperTrustError.codeIdentity }
        // The source app is authorized by its exact pin, including local ad-hoc Debug builds.
        guard expected.signingIdentifier == HelperServiceIdentity.helperIdentifier else { return code }
        guard let flags = fields[kSecCodeInfoFlags as String] as? NSNumber else { throw HelperTrustError.codeIdentity }
        let entitlements = fields[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
        guard fields[kSecCodeInfoEntitlements as String] == nil || entitlements != nil else { throw HelperTrustError.codeIdentity }
        var debug = false
        if let value = entitlements?["com.apple.security.get-task-allow"] {
            guard CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID(), let bool = value as? Bool else { throw HelperTrustError.codeIdentity }
            debug = bool
        }
        try validate(snapshot: Snapshot(signingIdentifier: identifier, cdhash: hash.map { String(format: "%02x", $0) }.joined(),
                                       hardenedRuntime: flags.uint32Value & SecCodeSignatureFlags.runtime.rawValue != 0,
                                       getTaskAllow: debug), against: expected)
        return code
    }

    private static func checkStatic(_ code: SecStaticCode, expected: ExactCodeIdentity) throws {
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidity(code, flags, try expected.requirement()) == errSecSuccess else { throw HelperTrustError.codeIdentity }
    }

    private static func sameSourceSnapshot(_ lhs: stat, _ rhs: stat) -> Bool {
        lhs.st_dev == rhs.st_dev && lhs.st_ino == rhs.st_ino && lhs.st_size == rhs.st_size
        && lhs.st_mode == rhs.st_mode && lhs.st_uid == rhs.st_uid && lhs.st_gid == rhs.st_gid
        && lhs.st_mtimespec.tv_sec == rhs.st_mtimespec.tv_sec && lhs.st_mtimespec.tv_nsec == rhs.st_mtimespec.tv_nsec
        && lhs.st_ctimespec.tv_sec == rhs.st_ctimespec.tv_sec && lhs.st_ctimespec.tv_nsec == rhs.st_ctimespec.tv_nsec
    }

    static func validate(code: SecCode, against expected: ExactCodeIdentity) throws {
        let requirement: SecRequirement
        do { requirement = try expected.requirement() }
        catch { throw HelperTrustError.codeIdentity }
        guard SecCodeCheckValidity(code, SecCSFlags(), requirement) == errSecSuccess else {
            throw HelperTrustError.codeIdentity
        }
        var information: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSDynamicInformation)
        let informationCode = unsafeBitCast(code, to: SecStaticCode.self)
        guard SecCodeCopySigningInformation(informationCode, flags, &information) == errSecSuccess,
              let fields = information as? [String: Any],
              let identifier = fields[kSecCodeInfoIdentifier as String] as? String,
              let hash = fields[kSecCodeInfoUnique as String] as? Data,
              let signatureFlags = fields[kSecCodeInfoFlags as String] as? NSNumber,
              let dynamicStatus = fields[kSecCodeInfoStatus as String] as? NSNumber else {
            throw HelperTrustError.codeIdentity
        }
        guard dynamicStatus.uint32Value & SecCodeStatus.valid.rawValue != 0 else {
            throw HelperTrustError.codeIdentity
        }
        let entitlements = fields[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
        guard fields[kSecCodeInfoEntitlements as String] == nil || entitlements != nil else {
            throw HelperTrustError.codeIdentity
        }
        var debug = false
        if let value = entitlements?["com.apple.security.get-task-allow"] {
            guard CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID(), let bool = value as? Bool else {
                throw HelperTrustError.codeIdentity
            }
            debug = bool
        }
        let runtimeMask = SecCodeSignatureFlags.runtime.rawValue
        try validate(snapshot: Snapshot(
            signingIdentifier: identifier,
            cdhash: hash.map { String(format: "%02x", $0) }.joined(),
            hardenedRuntime: signatureFlags.uint32Value & runtimeMask != 0,
            getTaskAllow: debug
        ), against: expected)
    }

    static func validate(snapshot: Snapshot, against expected: ExactCodeIdentity) throws {
        guard snapshot.signingIdentifier == expected.signingIdentifier, expected.cdhash == snapshot.cdhash,
              snapshot.hardenedRuntime, !snapshot.getTaskAllow else { throw HelperTrustError.codeIdentity }
    }
}
