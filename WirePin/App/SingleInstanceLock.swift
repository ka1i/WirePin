import Darwin
import Foundation

final class SingleInstanceLock {
    private let url: URL
    private var descriptor: Int32 = -1

    init(url: URL) { self.url = url }

    func acquire() throws -> Bool {
        if descriptor >= 0 { return true }
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let directory = open(parent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard directory >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(directory) }
        var directoryInfo = stat()
        guard fstat(directory, &directoryInfo) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard directoryInfo.st_uid == getuid(), directoryInfo.st_mode & 0o077 == 0 else {
            throw POSIXError(.EPERM)
        }

        let file = openat(directory, url.lastPathComponent, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard file >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var acquired = false
        defer { if !acquired { close(file) } }
        var info = stat()
        guard fstat(file, &info) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_mode & 0o077 == 0, info.st_nlink == 1 else { throw POSIXError(.EPERM) }
        guard flock(file, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            if code == EWOULDBLOCK { return false }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        descriptor = file
        acquired = true
        return true
    }

    deinit {
        if descriptor >= 0 { close(descriptor) }
    }
}
