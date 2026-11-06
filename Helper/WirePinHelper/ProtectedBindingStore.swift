import Darwin
import Foundation
import WirePinCore

/// Reads one immutable observation; authorization callers must reload before accepting work.
final class ProtectedBindingStore: Sendable {
    private static let maximumBytes = 16_384
    private typealias ReadBytes = @Sendable (Int32, UnsafeMutableRawPointer, Int) -> Int
    private let injectedRoot: Int32?
    private let expectedOwner: uid_t
    private let components: [String]
    private let readBytes: ReadBytes
    private let installation: HelperInstallation

    init(installation: HelperInstallation = try! HelperInstallation(appIdentifier: HelperServiceIdentity.appIdentifier)) {
        injectedRoot = nil
        expectedOwner = 0
        self.installation = installation
        components = ["Library", "Application Support", (installation.bindingDirectoryPath as NSString).lastPathComponent]
        readBytes = { Darwin.read($0, $1, $2) }
    }

    /// Internal descriptor boundary keeps fixtures out of production path and UID selection.
    init(rootDirectoryFD: Int32, expectedOwner: uid_t,
         installation: HelperInstallation = try! HelperInstallation(appIdentifier: HelperServiceIdentity.appIdentifier),
         readBytes: @escaping @Sendable (Int32, UnsafeMutableRawPointer, Int) -> Int = { Darwin.read($0, $1, $2) }) throws {
        let duplicated = Self.retry { fcntl(rootDirectoryFD, F_DUPFD_CLOEXEC, 0) }
        guard duplicated >= 0 else { throw HelperTrustError.unsafeFilesystem }
        injectedRoot = duplicated
        self.expectedOwner = expectedOwner
        self.installation = installation
        components = [(installation.bindingDirectoryPath as NSString).lastPathComponent]
        self.readBytes = readBytes
    }

    deinit { if let injectedRoot { close(injectedRoot) } }

    func load() throws -> HelperTrustBinding {
        let root = injectedRoot.map { descriptor in Self.retry { fcntl(descriptor, F_DUPFD_CLOEXEC, 0) } }
            ?? Self.retry { open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
        guard root >= 0 else { throw HelperTrustError.unsafeFilesystem }
        var descriptors = [root]
        defer { for descriptor in descriptors.reversed() { close(descriptor) } }
        var observations = [try directory(root, restricted: false)]
        for (index, component) in components.enumerated() {
            let descriptor = Self.retry { openat(descriptors.last!, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
            guard descriptor >= 0 else { throw HelperTrustError.unsafeFilesystem }
            descriptors.append(descriptor)
            observations.append(try directory(descriptor, restricted: index == components.count - 1))
        }
        let file = Self.retry { openat(descriptors.last!, "identity.json", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK) }
        guard file >= 0 else { throw HelperTrustError.unsafeFilesystem }
        defer { close(file) }
        let before = try bindingFile(file)
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: Self.maximumBytes + 1)
        while true {
            let count = buffer.withUnsafeMutableBytes { bytes in
                Self.retry { readBytes(file, bytes.baseAddress!, bytes.count) }
            }
            guard count >= 0, count <= buffer.count else { throw HelperTrustError.unsafeFilesystem }
            if count == 0 { break }
            guard count <= Self.maximumBytes - data.count else { throw HelperTrustError.invalidBinding }
            data.append(contentsOf: buffer.prefix(count))
        }
        guard data.count == before.st_size, Self.sameFileSnapshot(before, try bindingFile(file)) else {
            throw HelperTrustError.unsafeFilesystem
        }
        let binding = try HelperTrustBinding.decode(from: data)
        guard binding.app.signingIdentifier == installation.appIdentifier else { throw HelperTrustError.invalidBinding }
        for index in descriptors.indices {
            guard Self.sameIdentityAndProtection(observations[index], try directory(descriptors[index], restricted: index == descriptors.count - 1)) else {
                throw HelperTrustError.unsafeFilesystem
            }
            if index > 0 {
                try verifyPath(parent: descriptors[index - 1], name: components[index - 1], expected: observations[index], directory: true)
            }
        }
        try verifyPath(parent: descriptors.last!, name: "identity.json", expected: before, directory: false)
        guard Self.sameFileSnapshot(before, try bindingFile(file)) else { throw HelperTrustError.unsafeFilesystem }
        return binding
    }

    private func directory(_ descriptor: Int32, restricted: Bool) throws -> stat {
        let info = try metadata(descriptor)
        guard info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == expectedOwner,
              restricted ? info.st_mode & 0o7777 == 0o700 : info.st_mode & 0o022 == 0 else {
            throw HelperTrustError.unsafeFilesystem
        }
        try rejectACL(descriptor)
        return info
    }

    private func bindingFile(_ descriptor: Int32) throws -> stat {
        let info = try metadata(descriptor)
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == expectedOwner,
              info.st_mode & 0o7777 == 0o600, info.st_nlink == 1,
              info.st_size > 0, info.st_size <= Self.maximumBytes else { throw HelperTrustError.unsafeFilesystem }
        try rejectACL(descriptor)
        return info
    }

    private func metadata(_ descriptor: Int32) throws -> stat {
        var result = stat()
        guard Self.retry({ fstat(descriptor, &result) }) == 0 else { throw HelperTrustError.unsafeFilesystem }
        return result
    }

    private func rejectACL(_ descriptor: Int32) throws {
        var acl: acl_t?
        repeat { acl = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) } while acl == nil && errno == EINTR
        guard let acl else {
            guard errno == ENOENT else { throw HelperTrustError.unsafeFilesystem }
            return
        }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        guard acl_get_entry(acl, ACL_FIRST_ENTRY.rawValue, &entry) == -1, errno == EINVAL else {
            throw HelperTrustError.unsafeFilesystem
        }
    }

    private func verifyPath(parent: Int32, name: String, expected: stat, directory: Bool) throws {
        let flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | (directory ? O_DIRECTORY : 0)
        let descriptor = Self.retry { openat(parent, name, flags) }
        guard descriptor >= 0 else { throw HelperTrustError.unsafeFilesystem }
        defer { close(descriptor) }
        let actual = try metadata(descriptor)
        let matches = directory ? Self.sameIdentityAndProtection(expected, actual) : Self.sameFileSnapshot(expected, actual)
        guard matches else { throw HelperTrustError.unsafeFilesystem }
        try rejectACL(descriptor)
    }

    /// Unrelated directory entries may change without altering identity or access protection.
    private static func sameIdentityAndProtection(_ lhs: stat, _ rhs: stat) -> Bool {
        lhs.st_dev == rhs.st_dev && lhs.st_ino == rhs.st_ino && lhs.st_uid == rhs.st_uid && lhs.st_gid == rhs.st_gid
        && lhs.st_mode == rhs.st_mode && lhs.st_gen == rhs.st_gen
    }

    private static func sameFileSnapshot(_ lhs: stat, _ rhs: stat) -> Bool {
        sameIdentityAndProtection(lhs, rhs) && lhs.st_nlink == rhs.st_nlink && lhs.st_size == rhs.st_size
        && lhs.st_mtimespec.tv_sec == rhs.st_mtimespec.tv_sec && lhs.st_mtimespec.tv_nsec == rhs.st_mtimespec.tv_nsec
        && lhs.st_ctimespec.tv_sec == rhs.st_ctimespec.tv_sec && lhs.st_ctimespec.tv_nsec == rhs.st_ctimespec.tv_nsec
    }

    private static func retry<T: FixedWidthInteger & SignedInteger>(_ operation: () -> T) -> T {
        var result: T
        repeat { result = operation() } while result == -1 && errno == EINTR
        return result
    }
}
