import Darwin
import Foundation
import WirePinCore


enum ConfigurationImportFileError: Error, Equatable, Sendable {
    case unreadable
    case notRegularFile
    case tooLarge
    case changed
}

struct ConfigurationImportFile: Sendable {
    let source: Data
    let suggestedName: String

    static func isSystemConfiguration(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        return ["/etc/wireguard", "/private/etc/wireguard"].contains {
            path == $0 || path.hasPrefix($0 + "/")
        }
    }

    static func read(_ url: URL) throws -> ConfigurationImportFile {
        try Task.checkCancellation()
        guard url.isFileURL else { throw ConfigurationImportFileError.unreadable }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        return try url.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw ConfigurationImportFileError.unreadable }
            var original = stat()
            guard lstat(path, &original) == 0 else { throw ConfigurationImportFileError.unreadable }
            guard isRegular(original) else { throw ConfigurationImportFileError.notRegularFile }
            let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | O_CLOFORK)
            guard descriptor >= 0 else { throw ConfigurationImportFileError.unreadable }
            defer { close(descriptor) }

            var opened = stat()
            guard fstat(descriptor, &opened) == 0 else { throw ConfigurationImportFileError.unreadable }
            guard isRegular(opened) else { throw ConfigurationImportFileError.notRegularFile }
            guard sameVersion(original, opened) else { throw ConfigurationImportFileError.changed }
            let maximumBytes = ConfigurationParser.maximumBytes
            guard opened.st_size <= maximumBytes else { throw ConfigurationImportFileError.tooLarge }

            var source = Data()
            var buffer = [UInt8](repeating: 0, count: 16_384)
            while source.count <= maximumBytes {
                try Task.checkCancellation()
                let remaining = maximumBytes + 1 - source.count
                let count = buffer.withUnsafeMutableBytes {
                    Darwin.read(descriptor, $0.baseAddress, min($0.count, remaining))
                }
                if count < 0 {
                    if errno == EINTR { continue }
                    throw ConfigurationImportFileError.unreadable
                }
                if count == 0 { break }
                source.append(contentsOf: buffer.prefix(count))
            }
            try Task.checkCancellation()
            var finished = stat()
            var currentPath = stat()
            guard fstat(descriptor, &finished) == 0, lstat(path, &currentPath) == 0 else {
                throw ConfigurationImportFileError.changed
            }
            guard sameVersion(opened, finished), sameVersion(opened, currentPath) else {
                throw ConfigurationImportFileError.changed
            }
            guard source.count <= maximumBytes else { throw ConfigurationImportFileError.tooLarge }
            guard source.count == finished.st_size else { throw ConfigurationImportFileError.changed }
            return ConfigurationImportFile(
                source: source,
                suggestedName: url.deletingPathExtension().lastPathComponent
            )
        }
    }

    private static func isRegular(_ value: stat) -> Bool {
        value.st_mode & S_IFMT == S_IFREG
    }

    private static func sameVersion(_ lhs: stat, _ rhs: stat) -> Bool {
        lhs.st_dev == rhs.st_dev && lhs.st_ino == rhs.st_ino &&
        lhs.st_mode == rhs.st_mode && lhs.st_size == rhs.st_size &&
        lhs.st_mtimespec.tv_sec == rhs.st_mtimespec.tv_sec &&
        lhs.st_mtimespec.tv_nsec == rhs.st_mtimespec.tv_nsec &&
        lhs.st_ctimespec.tv_sec == rhs.st_ctimespec.tv_sec &&
        lhs.st_ctimespec.tv_nsec == rhs.st_ctimespec.tv_nsec
    }
}
