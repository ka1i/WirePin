import Darwin
import Foundation
import WirePinCore

/// Publishes an installation with rollback; repair replaces only service files, never user records.
struct HelperInstallationTransaction {
    private enum Failure: Error { case cancelled, serviceRegistration }

    struct Dependencies: Sendable {
        let validateIdentity: @Sendable (FirstInstallRequest) throws -> Void
        let executablePath: @Sendable () throws -> String
        let validateStagedHelper: @Sendable (String, ExactCodeIdentity) throws -> Void
        let launchctl: @Sendable ([String]) throws -> Int32
        let cancelled: @Sendable () -> Bool
        var prepareRuntime: @Sendable (String) throws -> Void = { try WireGuardRuntimeInstaller.prepare(at: $0) }
        var stopTunnels: @Sendable (HelperInstallation, String?) throws -> Void = { _, _ in }
        var verifyTunnelAbsence: @Sendable (String) throws -> Void = { path in
            try WireGuardRuntime.load(directory: URL(fileURLWithPath: path)).requireNoRunningInterfaces()
        }

        static var live: Self {
            Self(validateIdentity: { request in
                try RunningCodeIdentity.validateSelf(against: request.helper)
                try RunningCodeIdentity.validateSourceApp(request)
            }, executablePath: { try RunningCodeIdentity.executablePath() },
                 validateStagedHelper: { try RunningCodeIdentity.validateStatic(path: $0, against: $1) },
                 launchctl: { try BoundedProcess.run(executable: "/bin/launchctl", arguments: $0) },
                 cancelled: { false }, stopTunnels: { installation, runtimePath in
                    let store = ConfigurationStore(installation: installation, lockOperations: false)
                    try TunnelService(environment: TunnelEngine(installation: installation, lockOperations: false, runtimeDirectory: runtimePath.map { URL(fileURLWithPath: $0) }).environment(store: store)).stopAll()
                 })
        }
    }

    private let rootDirectoryFD: Int32?
    private let expectedOwner: uid_t
    private let dependencies: Dependencies

    init() { rootDirectoryFD = nil; expectedOwner = 0; dependencies = .live }

    /// Explicit internal seam; production arguments cannot select paths, ownership, or adapters.
    init(rootDirectoryFD: Int32, expectedOwner: uid_t, dependencies: Dependencies) {
        self.rootDirectoryFD = rootDirectoryFD
        self.expectedOwner = expectedOwner
        self.dependencies = dependencies
    }

    func install(_ request: FirstInstallRequest) -> FirstInstallReceipt { execute(request, allowReplacement: false) }
    func repair(_ request: FirstInstallRequest) -> FirstInstallReceipt { execute(request, allowReplacement: true) }

    private func execute(_ request: FirstInstallRequest, allowReplacement: Bool) -> FirstInstallReceipt {
        var created: [OwnedFileSystemEntry] = []
        var backups: [(OwnedFileSystemEntry, OwnedDirectory, String)] = []
        var operationLock: HelperOperationLock?
        var wasRegistered = false
        var replacing = false
        var stopAttempted = false
        var registrationAttempted = false
        var registrationSucceeded = false
        var retainedBackups = false
        let installation = request.installation
        var outcome: FirstInstallOutcome = .failed
        do {
            try dependencies.validateIdentity(request)
            let executable = try readExecutingBinary()
            try checkCancellation()
            let rootFD = rootDirectoryFD.map { fcntl($0, F_DUPFD_CLOEXEC, 0) }
                ?? open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard rootFD >= 0 else { throw FileSystemError.unsafe }
            let root = try OwnedDirectory(fd: rootFD, owner: expectedOwner)
            let library = try root.child("Library")
            let daemons = try library.child("LaunchDaemons")
            let support = try library.child("Application Support")
            // This shared system container can be absent on a clean machine.
            if try !library.exists("PrivilegedHelperTools") {
                do { created.append(try library.makeDirectory("PrivilegedHelperTools", mode: 0o755)) }
                catch FileSystemError.occupied { /* Another namespace may have created the shared container. */ }
            }
            let tools = try library.child("PrivilegedHelperTools")
            operationLock = try HelperOperationLock(directory: tools, exclusive: true)
            let label = installation.serviceLabel
            let bindingName = (installation.bindingDirectoryPath as NSString).lastPathComponent
            wasRegistered = try isRegistered(label)
            let helperExists = try tools.exists(label)
            let daemonExists = try daemons.exists(label + ".plist")
            if !allowReplacement {
                guard !helperExists, !daemonExists, !wasRegistered else {
                    throw FileSystemError.occupied
                }
            }
            let existingBinding: OwnedDirectory?
            if try support.exists(bindingName) {
                // An uninstall retains this protected directory and its configuration records.
                guard allowReplacement || (try? support.child(bindingName).exists("identity.json")) == false else {
                    throw FileSystemError.occupied
                }
                existingBinding = try support.child(bindingName)
                try existingBinding?.verify(restricted: true)
            } else { existingBinding = nil }
            let bindingHasInstallation = try existingBinding.map {
                try $0.exists("identity.json") || $0.exists("tools")
            } ?? false
            replacing = allowReplacement && (wasRegistered || helperExists || daemonExists || bindingHasInstallation)
            if try tools.exists("." + label + ".install") {
                if wasRegistered {
                    stopAttempted = true
                    guard try dependencies.launchctl(["bootout", "system/" + label]) == 0,
                          try !isRegistered(label) else { throw Failure.serviceRegistration }
                }
                retainedBackups = try Self.prepareStagingDirectory(in: tools, installation: installation)
            }
            let stage = retainedBackups
                ? try OwnedFileSystemEntry(parent: tools, name: "." + label + ".install", directory: true)
                : try tools.makeDirectory("." + label + ".install", mode: 0o700)
            created.append(stage)
            let staging = try tools.child(stage.name)
            try staging.verify(restricted: true)
            let binary = try staging.write("helper", data: executable, mode: 0o500)
            try dependencies.validateStagedHelper(try OwnedDirectory.path(staging.fd) + "/helper", request.helper)
            let plist = try staging.write("daemon.plist", data: Self.daemonPlist(installation), mode: 0o644)
            let newBindingDirectory: OwnedFileSystemEntry?
            let binding: OwnedDirectory
            if let existingBinding { binding = existingBinding; newBindingDirectory = nil }
            else {
                let entry = try staging.makeDirectory("binding", mode: 0o700)
                newBindingDirectory = entry
                binding = try staging.child("binding")
            }
            // Stage identity separately when preserving an existing records directory.
            let identityParent = existingBinding == nil ? binding : staging
            let identity = try identityParent.write("identity.json", data: JSONEncoder().encode(HelperTrustBinding(request: request)), mode: 0o600)
            let runtime = try staging.makeDirectory("tools", mode: 0o700)
            try dependencies.prepareRuntime(try OwnedDirectory.path(staging.fd) + "/tools")
            let runtimeEntries = try WireGuardRuntimeInstaller.entries(in: staging, name: "tools").dropLast()
            try checkCancellation()
            try root.verify(); try library.verify(); try support.verify(); try daemons.verify(); try tools.verify()
            // Preserve earlier rollback generations until this replacement is registered.
            if retainedBackups { try Self.archiveBackups(in: staging) }
            if replacing {
                let stagedRuntime = try OwnedDirectory.path(staging.fd) + "/tools"
                // Updating service files requires an idle runtime; never disconnect on the user's behalf.
                try dependencies.verifyTunnelAbsence(stagedRuntime)
                // Validate all replacement targets before stopping the service or moving any file.
                let targets: [(OwnedDirectory, String, String)] = [(tools, label, "old-helper"), (daemons, label + ".plist", "old-daemon")]
                    + (existingBinding == nil ? [] : [(binding, "identity.json", "old-identity"), (binding, "tools", "old-tools")])
                var originals: [(OwnedFileSystemEntry, OwnedDirectory, String, String)] = []
                for (parent, name, backupName) in targets where try parent.exists(name) {
                    if name == "tools" { _ = try WireGuardRuntimeInstaller.entries(in: parent, name: name) }
                    else { try parent.validateFile(name) }
                    originals.append((try OwnedFileSystemEntry(parent: parent, name: name, directory: name == "tools"), parent, name, backupName))
                }
                if wasRegistered && !stopAttempted {
                    stopAttempted = true
                    guard try dependencies.launchctl(["bootout", "system/" + label]) == 0,
                          try !isRegistered(label) else { throw Failure.serviceRegistration }
                }
                for (entry, parent, name, backupName) in originals {
                    try entry.publish(to: staging, name: backupName)
                    backups.append((entry, parent, name))
                }
            }
            try checkCancellation()
            try binary.publish(to: tools, name: label)
            created.append(binary)
            try plist.publish(to: daemons, name: label + ".plist")
            created.append(plist)
            if let newBindingDirectory {
                try newBindingDirectory.publish(to: support, name: bindingName)
                created.append(newBindingDirectory)
            } else { try identity.publish(to: binding, name: "identity.json") }
            created.append(identity)
            try runtime.publish(to: binding, name: "tools")
            created.append(runtime)
            created.append(contentsOf: runtimeEntries.reversed())
            guard fsync(binding.fd) == 0, fsync(tools.fd) == 0, fsync(daemons.fd) == 0, fsync(support.fd) == 0 else {
                throw FileSystemError.failed
            }
            try checkCancellation()
            // Recheck that the service label is free immediately before bootstrapping.
            guard try !isRegistered(label) else { throw FileSystemError.occupied }
            registrationAttempted = true
            let status = try dependencies.launchctl(["bootstrap", "system", installation.daemonPath])
            guard status == 0 else { throw Failure.serviceRegistration }
            registrationSucceeded = true
            guard try isRegistered(label) else { throw Failure.serviceRegistration }
            try checkCancellation()
            // Removing backups commits the replacement. Cleanup failures after this point
            // must leave the registered installation intact, since rollback is no longer possible.
            do {
                for (entry, _, _) in backups {
                    if entry.directory {
                        for child in try WireGuardRuntimeInstaller.entries(in: entry.parent, name: entry.name).dropLast() {
                            guard child.remove() else { return receipt(request, .rollbackIncomplete) }
                        }
                    }
                    guard entry.remove() else { return receipt(request, .rollbackIncomplete) }
                }
                try Self.removeStagingDirectory(in: tools, installation: installation)
            } catch { return receipt(request, .rollbackIncomplete) }
            withExtendedLifetime(operationLock) {}
            return receipt(request, .installed)
        } catch is FileWriteFailure {
            outcome = .failed
        } catch Failure.serviceRegistration {
            outcome = .failed
        } catch TunnelFailure.busy {
            outcome = .occupied
        } catch HelperOperationLock.Failure.busy {
            outcome = .occupied
        } catch FileSystemError.occupied {
            outcome = .occupied
        } catch FileSystemError.unsafe {
            outcome = .rejected
        } catch HelperTrustError.codeIdentity {
            outcome = .rejected
        } catch {
            outcome = created.isEmpty && !registrationAttempted ? .rejected : .failed
            if case Failure.cancelled = error { outcome = .failed }
        }
        if registrationAttempted {
            do {
                if try isRegistered(installation.serviceLabel) {
                    // A failed or timed-out bootstrap does not establish ownership of this label.
                    guard registrationSucceeded else { return receipt(request, .rollbackIncomplete) }
                    guard try dependencies.launchctl(["bootout", "system/" + installation.serviceLabel]) == 0,
                          try !isRegistered(installation.serviceLabel) else { return receipt(request, .rollbackIncomplete) }
                }
            } catch { return receipt(request, .rollbackIncomplete) }
        }
        if stopAttempted && !registrationAttempted {
            // Never remove files while a failed stop may have left the old daemon running.
            guard (try? isRegistered(installation.serviceLabel)) == false else {
                for object in created.reversed() { _ = object.remove() }
                return receipt(request, .rollbackIncomplete)
            }
        }
        var clean = true
        // Keep the stage until original files have been restored.
        let stage = created.first { $0.directory && $0.name == "." + installation.serviceLabel + ".install" }
        let container = created.first { $0.directory && $0.name == "PrivilegedHelperTools" }
        for object in created.reversed() where object !== stage && object !== container {
            if !object.remove() { clean = false }
        }
        var restoredBackups = true
        for (entry, parent, name) in backups.reversed() {
            do { try entry.publish(to: parent, name: name); if fsync(parent.fd) != 0 { clean = false } }
            catch { clean = false; restoredBackups = false }
        }
        if let stage, restoredBackups {
            do {
                if retainedBackups { _ = try Self.prepareStagingDirectory(in: stage.parent, installation: installation) }
                else { try Self.removeStagingDirectory(in: stage.parent, installation: installation) }
            }
            catch { clean = false }
        }
        if let container, !container.remove() { clean = false }
        if replacing && wasRegistered && stopAttempted {
            do {
                guard try dependencies.launchctl(["bootstrap", "system", installation.daemonPath]) == 0,
                      try isRegistered(installation.serviceLabel) else { throw Failure.serviceRegistration }
            } catch { clean = false }
        }
        withExtendedLifetime(operationLock) {}
        return receipt(request, clean ? outcome : .rollbackIncomplete)
    }

    private func receipt(_ request: FirstInstallRequest, _ outcome: FirstInstallOutcome) -> FirstInstallReceipt {
        FirstInstallReceipt(requestID: request.requestID, outcome: outcome)
    }

    private func checkCancellation() throws { if dependencies.cancelled() { throw Failure.cancelled } }

    private func isRegistered(_ label: String) throws -> Bool {
        switch try dependencies.launchctl(["print", "system/" + label]) {
        case 0: return true
        case 113: return false // launchctl's ESRCH for a missing service in an existing domain.
        default: throw Failure.serviceRegistration
        }
    }

    private func readExecutingBinary() throws -> Data {
        let path = try dependencies.executablePath()
        let parentFD = open((path as NSString).deletingLastPathComponent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parentFD >= 0 else { throw FileSystemError.unsafe }
        let parent = try OwnedDirectory(fd: parentFD, owner: expectedOwner, restricted: true)
        let file = openat(parent.fd, (path as NSString).lastPathComponent, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard file >= 0 else { throw FileSystemError.unsafe }
        defer { close(file) }
        let before = try OwnedDirectory.metadata(file)
        guard before.st_mode & S_IFMT == S_IFREG, before.st_uid == expectedOwner,
              before.st_mode & 0o7777 == 0o500, before.st_nlink == 1,
              before.st_size > 0, before.st_size <= 128 * 1024 * 1024 else { throw FileSystemError.unsafe }
        try OwnedDirectory.rejectACL(file)
        var data = Data()
        var bytes = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = Darwin.read(file, &bytes, bytes.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw FileSystemError.failed }
            if count == 0 { break }
            guard data.count + count <= before.st_size else { throw FileSystemError.unsafe }
            data.append(contentsOf: bytes.prefix(count))
        }
        let after = try OwnedDirectory.metadata(file)
        guard before.st_size == data.count,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec, before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec, before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec, before.st_mode == after.st_mode,
              before.st_uid == after.st_uid, before.st_nlink == after.st_nlink else { throw FileSystemError.unsafe }
        return data
    }

    /// This fixed directory contains only installation staging. Remove links themselves,
    /// not their targets; incomplete files need no ownership or content validation.
    static func removeStagingDirectory(in tools: OwnedDirectory, installation: HelperInstallation) throws {
        let name = "." + installation.serviceLabel + ".install"
        guard try tools.exists(name) else { return }
        let path = (try OwnedDirectory.path(tools.fd) as NSString).appendingPathComponent(name)
        try FileManager.default.removeItem(atPath: path)
        guard fsync(tools.fd) == 0 else { throw FileSystemError.failed }
    }

    private static let backupNames = ["old-helper", "old-daemon", "old-identity", "old-tools"]

    /// Ordinary incomplete files are disposable; rollback generations are not.
    private static func prepareStagingDirectory(in tools: OwnedDirectory, installation: HelperInstallation) throws -> Bool {
        let name = "." + installation.serviceLabel + ".install"
        let path = (try OwnedDirectory.path(tools.fd) as NSString).appendingPathComponent(name)
        var info = stat()
        guard lstat(path, &info) == 0 else { throw FileSystemError.failed }
        if info.st_mode & S_IFMT == S_IFDIR {
            let entries = try FileManager.default.contentsOfDirectory(atPath: path)
            let preserved = Set(backupNames + ["previous"])
            if entries.contains(where: preserved.contains) {
                let directory = try tools.child(name)
                try directory.verify(restricted: true)
                for entry in entries where !preserved.contains(entry) {
                    try FileManager.default.removeItem(atPath: (path as NSString).appendingPathComponent(entry))
                }
                guard fsync(directory.fd) == 0 else { throw FileSystemError.failed }
                return true
            }
        }
        try removeStagingDirectory(in: tools, installation: installation)
        return false
    }

    private static func archiveBackups(in staging: OwnedDirectory) throws {
        let names = try backupNames.filter { try staging.exists($0) }
        guard !names.isEmpty else { return }
        if try !staging.exists("previous") { _ = try staging.makeDirectory("previous", mode: 0o700) }
        let previous = try staging.child("previous")
        try previous.verify(restricted: true)
        let generation = try previous.makeDirectory(UUID().uuidString, mode: 0o700)
        let directory = try previous.child(generation.name)
        for name in names {
            let entry = try OwnedFileSystemEntry(parent: staging, name: name, directory: name == "old-tools")
            try entry.publish(to: directory, name: name)
        }
        guard fsync(directory.fd) == 0, fsync(previous.fd) == 0, fsync(staging.fd) == 0 else { throw FileSystemError.failed }
    }

    static func daemonPlist(_ installation: HelperInstallation) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": installation.serviceLabel,
            "ProgramArguments": [installation.helperPath, "--serve", installation.appIdentifier],
            "MachServices": [installation.serviceLabel: true],
            "RunAtLoad": true,
            "UserName": "root",
            "GroupName": "wheel"
        ], format: .xml, options: 0)
    }
}
