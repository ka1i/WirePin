import Darwin
import Foundation
import WirePinCore

/// Owns configuration files, not tunnel processes. Imports never replace an existing entry.
final class ConfigurationStore: Sendable {
    private struct Metadata: Codable {
        let name: ConfigurationDisplayName
        let configurationFile: String
    }
    private let lock = NSLock()
    private let rootDirectoryFD: Int32?
    private let expectedOwner: uid_t
    private let lockOperations: Bool
    private let installation: HelperInstallation
    private let synchronizeDirectory: @Sendable (Int32) -> Bool

    init(installation: HelperInstallation = try! HelperInstallation(appIdentifier: HelperServiceIdentity.appIdentifier),
         rootDirectoryFD: Int32? = nil, expectedOwner: uid_t = 0, lockOperations: Bool = true,
         synchronizeDirectory: @escaping @Sendable (Int32) -> Bool = { fsync($0) == 0 }) {
        self.installation = installation
        self.rootDirectoryFD = rootDirectoryFD
        self.expectedOwner = expectedOwner
        self.lockOperations = lockOperations
        self.synchronizeDirectory = synchronizeDirectory
    }

    /// Runtime discovery needs names even when a saved file cannot currently be parsed.
    func interfaceNames() throws -> [InterfaceName] {
        try lock.withLock {
            let operation = try acquireOperationLock()
            defer { withExtendedLifetime(operation) {} }
            guard let (directory, _) = try directory(create: false) else { return [] }
            guard flock(directory.fd, LOCK_EX) == 0 else { throw ConfigurationFailureCode.storageUnavailable }
            defer { _ = flock(directory.fd, LOCK_UN) }
            return try configurationFiles(directory).compactMap { try? InterfaceName(String($0.dropLast(5))) }
        }
    }

    func list(validateRequest: () throws -> Void = {}) throws -> ConfigurationList {
        try lock.withLock {
            let operation = try acquireOperationLock()
            defer { withExtendedLifetime(operation) {} }
            try validateRequest()
            guard let (directory, _) = try directory(create: false) else { return ConfigurationList(configurations: []) }
            let metadataDirectory = try recordsDirectory(create: false)?.0
            let names = try configurationFiles(directory)
            var records: [StoredConfiguration] = []
            var unavailable = 0
            for file in names.sorted() {
                try validateRequest()
                do {
                    let name = try InterfaceName(String(file.dropLast(5)))
                    let displayName = try metadataDirectory.flatMap { metadataDirectory in
                        let file = name.value + ".json"
                        guard try metadataDirectory.exists(file) else { return nil as ConfigurationDisplayName? }
                        let metadata = try JSONDecoder().decode(Metadata.self, from: read(file, in: metadataDirectory))
                        guard metadata.configurationFile == name.value + ".conf" else { throw ConfigurationFailureCode.storageUnavailable }
                        return metadata.name
                    }
                    records.append(try StoredConfiguration(interfaceName: name, displayName: displayName, source: read(file, in: directory)))
                } catch { unavailable += 1 }
            }
            try validateRequest()
            return ConfigurationList(configurations: records, unavailableCount: unavailable)
        }
    }

    func importConfiguration(_ source: Data, name: InterfaceName, displayName: ConfigurationDisplayName? = nil,
                             validateRequest: () throws -> Void = {}) throws -> StoredConfiguration {
        try lock.withLock {
            let operation = try acquireOperationLock()
            defer { withExtendedLifetime(operation) {} }
            let record: StoredConfiguration
            do { record = try StoredConfiguration(interfaceName: name, displayName: displayName, source: source) }
            catch { throw ConfigurationFailureCode.invalidConfiguration }
            try validateRequest()
            guard let (directory, createdDirectory) = try directory(create: true) else { throw ConfigurationFailureCode.storageUnavailable }
            var published = false
            defer { if !published { _ = createdDirectory?.remove() } }
            let names = try configurationFiles(directory)
            guard !names.contains(where: { String($0.dropLast(5)).lowercased() == name.value.lowercased() }) else {
                throw ConfigurationFailureCode.nameConflict
            }
            try requireUniqueDisplayName(record.displayName, excluding: nil, files: names)
            guard names.count < ConfigurationLimits.maximumConfigurations else { throw ConfigurationFailureCode.capacityExceeded }
            guard let (metadataDirectory, createdRecords) = try recordsDirectory(create: true) else { throw ConfigurationFailureCode.storageUnavailable }
            defer { if !published { _ = createdRecords?.remove() } }
            let metadataName = name.value + ".json"
            if try metadataDirectory.exists(metadataName) {
                // A process exit can leave metadata durable before its configuration is published.
                // Only reclaim a valid record for this missing configuration, under the same locks.
                do {
                    let orphan = try JSONDecoder().decode(Metadata.self, from: read(metadataName, in: metadataDirectory))
                    guard orphan.configurationFile == name.value + ".conf" else { throw FileSystemError.occupied }
                    let entry = try OwnedFileSystemEntry(parent: metadataDirectory, name: metadataName, directory: false)
                    guard entry.remove(), synchronizeDirectory(metadataDirectory.fd) else { throw FileSystemError.failed }
                } catch { throw ConfigurationFailureCode.storageUnavailable }
            }
            let temporary: OwnedFileSystemEntry
            do { temporary = try directory.write(".WirePin-" + UUID().uuidString + ".tmp", data: source, mode: 0o600) }
            catch let error as FileWriteFailure { _ = error.object.remove(); throw ConfigurationFailureCode.storageUnavailable }
            catch { throw ConfigurationFailureCode.storageUnavailable }
            defer { if !published { _ = temporary.remove() } }
            let metadata: OwnedFileSystemEntry
            do {
                metadata = try metadataDirectory.write(".WirePin-" + UUID().uuidString + ".tmp", data: JSONEncoder().encode(Metadata(name: record.displayName, configurationFile: name.value + ".conf")), mode: 0o600)
            } catch let error as FileWriteFailure { _ = error.object.remove(); throw ConfigurationFailureCode.storageUnavailable }
            catch { throw ConfigurationFailureCode.storageUnavailable }
            defer { if !published { _ = metadata.remove() } }
            try validateRequest()
            do {
                try metadata.publish(to: metadataDirectory, name: name.value + ".json")
                // The display name must be durable before the configuration becomes visible.
                guard synchronizeDirectory(metadataDirectory.fd) else { throw FileSystemError.failed }
            } catch { throw ConfigurationFailureCode.storageUnavailable }
            try validateRequest()
            do { try temporary.publish(to: directory, name: name.value + ".conf") }
            catch FileSystemError.occupied { throw ConfigurationFailureCode.nameConflict }
            catch { throw ConfigurationFailureCode.storageUnavailable }
            published = true
            // Publication has committed. A subsequent failure must not claim the file is absent.
            guard synchronizeDirectory(directory.fd) else { throw ConfigurationFailureCode.unconfirmed }
            return record
        }
    }

    /// Reads the current source for a validated execution snapshot.
    func readSource(_ name: InterfaceName) throws -> Data {
        try withConfigurationDirectory(name) { try readExisting(name, in: $0) }
    }

    private func withConfigurationDirectory<T>(_ name: InterfaceName, _ body: (OwnedDirectory) throws -> T) throws -> T {
        try lock.withLock {
            let operation = try acquireOperationLock()
            defer { withExtendedLifetime(operation) {} }
            guard let (directory, _) = try directory(create: false) else { throw ConfigurationFailureCode.notFound }
            // Coordinate separate store instances as well as callers of this instance.
            guard flock(directory.fd, LOCK_EX) == 0 else { throw ConfigurationFailureCode.storageUnavailable }
            defer { _ = flock(directory.fd, LOCK_UN) }
            return try body(directory)
        }
    }

    private func readExisting(_ name: InterfaceName, in directory: OwnedDirectory) throws -> Data {
        guard try directory.exists(name.value + ".conf") else { throw ConfigurationFailureCode.notFound }
        return try read(name.value + ".conf", in: directory)
    }

    func details(_ name: InterfaceName, validateRequest: () throws -> Void = {}) throws -> ConfigurationDetails {
        try withConfigurationDirectory(name) { directory in
            try validateRequest()
            let source = try readExisting(name, in: directory)
            let displayName = try displayName(name)
            let details: ConfigurationDetails
            do { details = try ConfigurationDetails(interfaceName: name, displayName: displayName, source: source) }
            catch { throw ConfigurationFailureCode.invalidConfiguration }
            try validateRequest()
            return details
        }
    }

    private func requireUniqueDisplayName(_ candidate: ConfigurationDisplayName, excluding excluded: InterfaceName?, files: [String]) throws {
        for file in files {
            guard let name = try? InterfaceName(String(file.dropLast(5))), name != excluded else { continue }
            let existing = try displayName(name)?.value ?? name.value
            guard existing.caseInsensitiveCompare(candidate.value) != .orderedSame else { throw ConfigurationFailureCode.displayNameConflict }
        }
    }

    private func displayName(_ name: InterfaceName) throws -> ConfigurationDisplayName? {
        guard let (directory, _) = try recordsDirectory(create: false), try directory.exists(name.value + ".json") else { return nil }
        do {
            let metadata = try JSONDecoder().decode(Metadata.self, from: read(name.value + ".json", in: directory))
            guard metadata.configurationFile == name.value + ".conf" else { throw ConfigurationFailureCode.storageUnavailable }
            return metadata.name
        } catch { throw ConfigurationFailureCode.storageUnavailable }
    }

    private func acquireOperationLock() throws -> HelperOperationLock? {
        guard lockOperations else { return nil }
        do {
            let fd = rootDirectoryFD.map { fcntl($0, F_DUPFD_CLOEXEC, 0) }
                ?? open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw FileSystemError.unsafe }
            let root = try OwnedDirectory(fd: fd, owner: expectedOwner)
            guard try root.exists("Library") else { return nil }
            let library = try root.child("Library")
            guard try library.exists("PrivilegedHelperTools") else { return nil }
            return try HelperOperationLock(directory: library.child("PrivilegedHelperTools"), exclusive: false)
        } catch { throw ConfigurationFailureCode.storageUnavailable }
    }

    private func directory(create: Bool) throws -> (OwnedDirectory, OwnedFileSystemEntry?)? {
        let components: [String]
        if installation.appIdentifier == HelperServiceIdentity.appIdentifier {
            components = ["private", "etc", "wireguard"]
        } else {
            // Isolated builds keep test configurations inside their own helper namespace.
            components = ["Library", "Application Support", (installation.bindingDirectoryPath as NSString).lastPathComponent, "configurations"]
        }
        return try directory(components: components, create: create)
    }

    private func recordsDirectory(create: Bool) throws -> (OwnedDirectory, OwnedFileSystemEntry?)? {
        try directory(components: ["Library", "Application Support", (installation.bindingDirectoryPath as NSString).lastPathComponent, "records"], create: create)
    }

    private func directory(components: [String], create: Bool) throws -> (OwnedDirectory, OwnedFileSystemEntry?)? {
        do {
            let fd = rootDirectoryFD.map { fcntl($0, F_DUPFD_CLOEXEC, 0) }
                ?? open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw FileSystemError.unsafe }
            var parent = try OwnedDirectory(fd: fd, owner: expectedOwner)
            for component in components.dropLast() {
                guard try parent.exists(component) else {
                    if !create { return nil }
                    throw FileSystemError.unsafe
                }
                parent = try parent.child(component)
            }
            let leaf = components.last!
            var created: OwnedFileSystemEntry?
            if try !parent.exists(leaf) {
                guard create else { return nil }
                do { created = try parent.makeDirectory(leaf, mode: 0o700) }
                catch FileSystemError.occupied { }
            }
            if let created, !synchronizeDirectory(parent.fd) {
                _ = created.remove()
                throw FileSystemError.failed
            }
            return (try parent.child(leaf), created)
        } catch { throw ConfigurationFailureCode.storageUnavailable }
    }

    private func configurationFiles(_ directory: OwnedDirectory) throws -> [String] {
        let duplicate = fcntl(directory.fd, F_DUPFD_CLOEXEC, 0)
        guard duplicate >= 0 else { throw ConfigurationFailureCode.storageUnavailable }
        guard let stream = fdopendir(duplicate) else { close(duplicate); throw ConfigurationFailureCode.storageUnavailable }
        defer { closedir(stream) }
        var names: [String] = []
        errno = 0
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            if name.lowercased().hasSuffix(".conf") {
                names.append(name)
                guard names.count <= ConfigurationLimits.maximumConfigurations else { throw ConfigurationFailureCode.capacityExceeded }
            }
            errno = 0
        }
        guard errno == 0 else { throw ConfigurationFailureCode.storageUnavailable }
        return names
    }

    private func read(_ name: String, in directory: OwnedDirectory) throws -> Data {
        let fd = openat(directory.fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw ConfigurationFailureCode.storageUnavailable }
        defer { close(fd) }
        let before = try OwnedDirectory.metadata(fd)
        guard before.st_mode & S_IFMT == S_IFREG, before.st_uid == expectedOwner,
              before.st_mode & 0o7022 == 0, before.st_nlink == 1,
              before.st_size >= 0, before.st_size <= ConfigurationParser.maximumBytes else {
            throw ConfigurationFailureCode.storageUnavailable
        }
        try OwnedDirectory.rejectACL(fd)
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while data.count <= ConfigurationParser.maximumBytes {
            let count = buffer.withUnsafeMutableBytes {
                Darwin.read(fd, $0.baseAddress, min($0.count, ConfigurationParser.maximumBytes + 1 - data.count))
            }
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw ConfigurationFailureCode.storageUnavailable }
            if count == 0 { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        let after = try OwnedDirectory.metadata(fd)
        var path = stat()
        guard fstatat(directory.fd, name, &path, AT_SYMLINK_NOFOLLOW) == 0,
              unchanged(before, after), unchanged(before, path), data.count == before.st_size else {
            throw ConfigurationFailureCode.storageUnavailable
        }
        return data
    }

    private func unchanged(_ a: stat, _ b: stat) -> Bool {
        a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_mode == b.st_mode && a.st_uid == b.st_uid && a.st_nlink == b.st_nlink &&
            a.st_size == b.st_size && a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec &&
            a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
    }
}
