import Darwin

/// Kernel locks on the protected helper container coordinate daemon requests with maintenance.
/// No removable lock file: unlinking one would allow two processes to lock different inodes.
final class HelperOperationLock {
    enum Failure: Error { case busy }
    private let fd: Int32

    init(directory: OwnedDirectory, exclusive: Bool) throws {
        let opened = openat(directory.fd, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard opened >= 0 else { throw FileSystemError.unsafe }
        guard flock(opened, (exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0 else {
            close(opened)
            throw Failure.busy
        }
        fd = opened
    }

    deinit { flock(fd, LOCK_UN); close(fd) }
}
