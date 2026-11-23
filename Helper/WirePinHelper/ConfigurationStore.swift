import Darwin
import Foundation
import WirePinCore

/// The configuration was unlinked but metadata cleanup or durability could not be confirmed.
/// All other errors from delete guarantee that the configuration was not removed.
struct ConfigurationDeletionUnconfirmed: Error {}

/// Owns configuration files and revision-checked mutations, never tunnel processes.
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
    private let replaceFile: @Sendable (Int32, String, String) throws -> Void

    init(installation: HelperInstallation = try! HelperInstallation(appIdentifier: HelperServiceIdentity.appIdentifier),
         rootDirectoryFD: Int32? = nil, expectedOwner: uid_t = 0, lockOperations: Bool = true,
         synchronizeDirectory: @escaping @Sendable (Int32) -> Bool = { fsync($0) == 0 },
         replaceFile: @escaping @Sendable (Int32, String, String) throws -> Void = { fd, source, target in
             guard renameat(fd, source, fd, target) == 0 else { throw FileSystemError.failed }
         }) {
        self.installation = installation
        self.rootDirectoryFD = rootDirectoryFD
        self.expectedOwner = expectedOwner
        self.lockOperations = lockOperations
        self.synchronizeDirectory = synchronizeDirectory
        self.replaceFile = replaceFile
    }

    func list(validateRequest: () throws -> Void = {}) throws -> ConfigurationList {
        try lock.withLock {
            let operation = try acquireOperationLock()
            defer { withExtendedLifetime(operation) {} }
            try validateRequest()
            guard let (directory, _) = try directory(create: false) else { return ConfigurationList(configurations: []) }
            guard flock(directory.fd, LOCK_EX) == 0 else { throw ConfigurationFailureCode.storageUnavailable }
            defer { _ = flock(directory.fd, LOCK_UN) }
            let metadataDirectory = try recordsDirectory(create: false)?.0
            let names = try configurationFiles(directory)
            var records: [StoredConfiguration] = []
            var unavailable: [UnavailableConfiguration] = []
            for file in names.sorted() {
                try validateRequest()
                do {
                    let name = try InterfaceName(String(file.dropLast(5)))
                    guard file == name.value + ".conf" else { throw ConfigurationFailureCode.storageUnavailable }
                    let displayName = try metadataDirectory.flatMap { metadataDirectory in
                        let file = name.value + ".json"
                        guard try metadataDirectory.exists(file) else { return nil as ConfigurationDisplayName? }
                        let metadata = try JSONDecoder().decode(Metadata.self, from: read(file, in: metadataDirectory))
                        guard metadata.configurationFile == name.value + ".conf" else { throw ConfigurationFailureCode.storageUnavailable }
                        return metadata.name
                    }
                    let source = try ConfigurationSource(interfaceName: name, source: read(file, in: directory))
                    do {
                        records.append(try StoredConfiguration(interfaceName: name, displayName: displayName, source: source.source))
                    } catch is ConfigurationParseError {
                        let reference = try ConfigurationReference(interfaceName: name, displayName: displayName, revision: source.revision)
                        unavailable.append(try UnavailableConfiguration(fileName: file, failure: .invalidConfiguration, repairReference: reference))
                    }
                } catch {
                    let code: ConfigurationFailureCode = error is ConfigurationParseError || error is InterfaceNameError ? .invalidConfiguration : .storageUnavailable
                    unavailable.append(try UnavailableConfiguration(fileName: file, failure: code))
                }
            }
            try validateRequest()
            return ConfigurationList(configurations: records, unavailableConfigurations: unavailable)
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
            guard flock(directory.fd, LOCK_EX) == 0 else { throw ConfigurationFailureCode.storageUnavailable }
            defer { _ = flock(directory.fd, LOCK_UN) }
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

    /// Bounded UTF-8 original bytes, including malformed syntax. Reading never rewrites them.
    /// Execution callers must validate before changing the current tunnel.
    func readSource(_ name: InterfaceName) throws -> Data {
        try source(name).source
    }

    /// A safely opened file in this installation's namespace, suitable for an immediate snapshot read.
    /// Callers must copy it before launching a tunnel; the live file may subsequently be edited.
    func configurationURL(_ name: InterfaceName) throws -> URL {
        try withConfigurationDirectory(name) { directory in
            _ = try readExisting(name, in: directory)
            return URL(fileURLWithPath: try OwnedDirectory.path(directory.fd), isDirectory: true)
                .appendingPathComponent(name.value + ".conf")
        }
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

    func source(_ name: InterfaceName, validateRequest: () throws -> Void = {}) throws -> ConfigurationSource {
        try withConfigurationDirectory(name) { directory in
            try validateRequest()
            let result = try ConfigurationSource(interfaceName: name, source: readExisting(name, in: directory))
            try validateRequest()
            return result
        }
    }

    func checkRevision(_ name: InterfaceName, expectedRevision: String) throws {
        try withConfigurationDirectory(name) { directory in
            _ = try checkedSource(name, expectedRevision: expectedRevision, in: directory)
        }
    }

    func rename(_ name: InterfaceName, displayName: ConfigurationDisplayName, expectedRevision: String,
                validateRequest: () throws -> Void = {}) throws -> StoredConfiguration {
        try withConfigurationDirectory(name) { directory in
            try validateRequest()
            let source = try checkedSource(name, expectedRevision: expectedRevision, in: directory)
            let record: StoredConfiguration
            do { record = try StoredConfiguration(interfaceName: name, displayName: displayName, source: source) }
            catch { throw ConfigurationFailureCode.invalidConfiguration }
            try requireUniqueDisplayName(displayName, excluding: name, files: configurationFiles(directory))
            guard let (records, _) = try recordsDirectory(create: true) else { throw ConfigurationFailureCode.storageUnavailable }
            let target = name.value + ".json"
            // Existing records must be safe regular files before replacement, even if JSON is damaged.
            if try records.exists(target) { _ = try read(target, in: records) }
            let metadata = try JSONEncoder().encode(Metadata(name: displayName, configurationFile: name.value + ".conf"))
            try replace(target, data: metadata, in: records) {
                try validateRequest()
                _ = try self.checkedSource(name, expectedRevision: expectedRevision, in: directory)
            }
            return record
        }
    }

    func save(_ name: InterfaceName, source: Data, expectedRevision: String,
              validateRequest: () throws -> Void = {}) throws -> StoredConfiguration {
        try withConfigurationDirectory(name) { directory in
            try validateRequest()
            _ = try checkedSource(name, expectedRevision: expectedRevision, in: directory)
            let record: StoredConfiguration
            do { record = try StoredConfiguration(interfaceName: name, displayName: displayName(name), source: source) }
            catch let code as ConfigurationFailureCode { throw code }
            catch { throw ConfigurationFailureCode.invalidConfiguration }
            try replace(name.value + ".conf", data: source, in: directory) {
                try validateRequest()
                _ = try self.checkedSource(name, expectedRevision: expectedRevision, in: directory)
            }
            return record
        }
    }

    /// The service must stop the interface first. Revision is rechecked after that boundary.
    func delete(_ name: InterfaceName, expectedRevision: String,
                validateRequest: () throws -> Void = {}) throws {
        try withConfigurationDirectory(name) { directory in
            try validateRequest()
            _ = try checkedSource(name, expectedRevision: expectedRevision, in: directory)
            let records = try recordsDirectory(create: false)?.0
            let metadataName = name.value + ".json"
            var metadata: OwnedFileSystemEntry?
            if let records, try records.exists(metadataName) {
                _ = try read(metadataName, in: records)
                metadata = try OwnedFileSystemEntry(parent: records, name: metadataName, directory: false)
            }
            let file = try OwnedFileSystemEntry(parent: directory, name: name.value + ".conf", directory: false)
            try validateRequest()
            _ = try checkedSource(name, expectedRevision: expectedRevision, in: directory)
            guard file.remove() else { throw ConfigurationFailureCode.storageUnavailable }
            // Once the configuration is unlinked, failures are uncertain rather than claiming no deletion.
            if let metadata, !metadata.remove() { throw ConfigurationDeletionUnconfirmed() }
            let sourceSynced = synchronizeDirectory(directory.fd)
            let metadataSynced = records.map { synchronizeDirectory($0.fd) } ?? true
            guard sourceSynced && metadataSynced else { throw ConfigurationDeletionUnconfirmed() }
        }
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

    private func checkedSource(_ name: InterfaceName, expectedRevision: String, in directory: OwnedDirectory) throws -> Data {
        guard ConfigurationRevision.isValid(expectedRevision) else { throw ConfigurationFailureCode.invalidRequest }
        let source = try readExisting(name, in: directory)
        guard ConfigurationRevision.digest(source) == expectedRevision else { throw ConfigurationFailureCode.configurationConflict }
        return source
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

    private func replace(_ target: String, data: Data, in directory: OwnedDirectory,
                         beforeCommit: () throws -> Void) throws {
        let temporary: OwnedFileSystemEntry
        do { temporary = try directory.write(".WirePin-" + UUID().uuidString + ".tmp", data: data, mode: 0o600) }
        catch let error as FileWriteFailure { _ = error.object.remove(); throw ConfigurationFailureCode.storageUnavailable }
        catch { throw ConfigurationFailureCode.storageUnavailable }
        defer { _ = temporary.remove() }
        try beforeCommit()
        do {
            try directory.verify()
            try replaceFile(directory.fd, temporary.name, target)
        } catch { throw ConfigurationFailureCode.storageUnavailable }
        guard synchronizeDirectory(directory.fd) else { throw ConfigurationFailureCode.unconfirmed }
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
