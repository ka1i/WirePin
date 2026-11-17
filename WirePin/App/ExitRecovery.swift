import Darwin
import Foundation

@MainActor
final class ExitRecovery {
    private static let legacyKey = "WirePin.unconfirmedExit"
    private let markerURL: URL
    private let defaults: UserDefaults
    private(set) var pending: UUID?

    init(markerURL: URL = URL.applicationSupportDirectory.appending(path: "com.ixayda.WirePin/exit.pending"),
         defaults: UserDefaults = .standard) {
        self.markerURL = markerURL
        self.defaults = defaults
    }

    var hasUnconfirmedExit: Bool {
        FileManager.default.fileExists(atPath: markerURL.path) || defaults.bool(forKey: Self.legacyKey)
    }

    func begin() throws -> UUID {
        let identifier = UUID()
        let directory = markerURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try Data(identifier.uuidString.utf8).write(to: markerURL, options: .atomic)
        let file = try FileHandle(forWritingTo: markerURL)
        try file.synchronize()
        try file.close()
        try synchronizeDirectory()
        pending = identifier
        return identifier
    }

    @discardableResult
    func finish(_ identifier: UUID, confirmed: Bool) -> Bool {
        guard pending == identifier else { return false }
        pending = nil
        if confirmed { try? clear() }
        return true
    }

    func clear() throws {
        if FileManager.default.fileExists(atPath: markerURL.path) {
            try FileManager.default.removeItem(at: markerURL)
            try synchronizeDirectory()
        }
        defaults.removeObject(forKey: Self.legacyKey)
    }

    private func synchronizeDirectory() throws {
        let fd = open(markerURL.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}
