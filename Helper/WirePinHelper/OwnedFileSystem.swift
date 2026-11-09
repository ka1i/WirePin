import Darwin
import Foundation

enum FileSystemError: Error { case occupied, unsafe, failed }

/// Mutations use held directory descriptors and track ownership for rollback.
final class OwnedDirectory {
    let fd: Int32
    let owner: uid_t

    init(fd: Int32, owner: uid_t, restricted: Bool = false) throws {
        self.fd = fd
        self.owner = owner
        try verify(restricted: restricted)
    }

    deinit { close(fd) }

    func verify(restricted: Bool = false) throws {
        let info = try Self.metadata(fd)
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == owner,
              restricted ? info.st_mode & 0o7777 == 0o700 : info.st_mode & 0o7022 == 0 else { throw FileSystemError.unsafe }
        try Self.rejectACL(fd)
    }

    func child(_ name: String) throws -> OwnedDirectory {
        let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard child >= 0 else { throw FileSystemError.unsafe }
        return try OwnedDirectory(fd: child, owner: owner)
    }

    func exists(_ name: String) throws -> Bool {
        var info = stat()
        if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { return true }
        guard errno == ENOENT else { throw FileSystemError.unsafe }
        return false
    }

    func entryNames(maximumCount: Int) throws -> [String] {
        let duplicate = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard duplicate >= 0 else { throw FileSystemError.unsafe }
        guard let stream = fdopendir(duplicate) else { close(duplicate); throw FileSystemError.unsafe }
        defer { closedir(stream) }
        var names: [String] = []
        errno = 0
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            if name != "." && name != ".." { names.append(name) }
            guard names.count <= maximumCount else { throw FileSystemError.unsafe }
            errno = 0
        }
        guard errno == 0 else { throw FileSystemError.unsafe }
        return names
    }

    func validateFile(_ name: String, mode: mode_t? = nil) throws {
        _ = try read(name, maximumBytes: 128 * 1024 * 1024, mode: mode)
    }

    func read(_ name: String, maximumBytes: Int, mode: mode_t? = nil) throws -> Data {
        let file = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard file >= 0 else { throw FileSystemError.unsafe }
        defer { close(file) }
        let before = try Self.metadata(file)
        guard before.st_mode & S_IFMT == S_IFREG, before.st_uid == owner,
              before.st_mode & 0o7022 == 0, before.st_nlink == 1,
              before.st_size >= 0, before.st_size <= maximumBytes,
              mode.map({ before.st_mode & 0o7777 == $0 }) ?? true else { throw FileSystemError.unsafe }
        try Self.rejectACL(file)
        var bytes = [UInt8](repeating: 0, count: 65_536)
        var data = Data()
        while true {
            let count = Darwin.read(file, &bytes, bytes.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0, data.count + count <= maximumBytes else { throw FileSystemError.unsafe }
            if count == 0 { break }
            data.append(contentsOf: bytes.prefix(count))
        }
        let after = try Self.metadata(file)
        var path = stat()
        guard fstatat(fd, name, &path, AT_SYMLINK_NOFOLLOW) == 0,
              before.st_dev == path.st_dev, before.st_ino == path.st_ino,
              before.st_size == data.count, before.st_size == after.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { throw FileSystemError.unsafe }
        return data
    }

    func makeDirectory(_ name: String, mode: mode_t) throws -> OwnedFileSystemEntry {
        guard mkdirat(fd, name, mode) == 0 else { throw errno == EEXIST ? FileSystemError.occupied : .failed }
        // A newly created child cannot inherit an ACL: its parent was checked before creation.
        return try OwnedFileSystemEntry(parent: self, name: name, directory: true)
    }

    func write(_ name: String, data: Data, mode: mode_t) throws -> OwnedFileSystemEntry {
        let file = openat(fd, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw errno == EEXIST ? FileSystemError.occupied : .failed }
        defer { close(file) }
        let object = try OwnedFileSystemEntry(parent: self, name: name, directory: false)
        do {
            try data.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    let count = Darwin.write(file, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0 else { throw FileSystemError.failed }
                    offset += count
                }
            }
            guard fchmod(file, mode) == 0, fsync(file) == 0 else { throw FileSystemError.failed }
            return object
        } catch {
            // If cleanup fails, leave an owned record for the transaction's rollback.
            throw FileWriteFailure(object: object)
        }
    }

    static func metadata(_ fd: Int32) throws -> stat {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw FileSystemError.unsafe }
        return info
    }

    static func rejectACL(_ fd: Int32) throws {
        guard let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) else {
            guard errno == ENOENT else { throw FileSystemError.unsafe }
            return
        }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        guard acl_get_entry(acl, ACL_FIRST_ENTRY.rawValue, &entry) == -1, errno == EINVAL else { throw FileSystemError.unsafe }
    }

    static func path(_ fd: Int32) throws -> String {
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &path) == 0 else { throw FileSystemError.unsafe }
        return String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

// This error is caught synchronously inside the owning transaction.
struct FileWriteFailure: Error, @unchecked Sendable { let object: OwnedFileSystemEntry }

/// Identity-based ownership prevents rollback from deleting a replacement object.
final class OwnedFileSystemEntry {
    private(set) var parent: OwnedDirectory
    private(set) var name: String
    let directory: Bool
    private let device: dev_t
    private let inode: ino_t

    init(parent: OwnedDirectory, name: String, directory: Bool) throws {
        self.parent = parent
        self.name = name
        self.directory = directory
        var info = stat()
        guard fstatat(parent.fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_uid == parent.owner,
              info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG) else { throw FileSystemError.unsafe }
        device = info.st_dev
        inode = info.st_ino
    }

    func publish(to destination: OwnedDirectory, name: String) throws {
        try parent.verify()
        try destination.verify()
        guard matches() else { throw FileSystemError.unsafe }
        guard renameatx_np(parent.fd, self.name, destination.fd, name, UInt32(RENAME_EXCL)) == 0 else {
            throw errno == EEXIST ? FileSystemError.occupied : .failed
        }
        parent = destination
        self.name = name
    }

    func remove() -> Bool {
        guard matches() else { return false }
        return unlinkat(parent.fd, name, directory ? AT_REMOVEDIR : 0) == 0
    }

    private func matches() -> Bool {
        var info = stat()
        return fstatat(parent.fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0
            && info.st_dev == device && info.st_ino == inode && info.st_uid == parent.owner
    }
}
