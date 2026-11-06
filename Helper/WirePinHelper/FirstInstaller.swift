import Darwin
import Foundation
import WirePinCore

/// Installs one previously unoccupied namespace. There is deliberately no replacement path.
struct FirstInstaller {
    private enum Failure: Error { case cancelled, serviceRegistration }

    struct Dependencies: Sendable {
        let validateIdentity: @Sendable (FirstInstallRequest) throws -> Void
        let executablePath: @Sendable () throws -> String
        let validateStagedHelper: @Sendable (String, ExactCodeIdentity) throws -> Void
        let launchctl: @Sendable ([String]) throws -> Int32
        let cancelled: @Sendable () -> Bool

        static var live: Self {
            Self(validateIdentity: { request in
                try RunningCodeIdentity.validateSelf(against: request.helper)
                try RunningCodeIdentity.validateSourceApp(request)
            }, executablePath: { try RunningCodeIdentity.executablePath() },
                 validateStagedHelper: { try RunningCodeIdentity.validateStatic(path: $0, against: $1) },
                 launchctl: { try BoundedProcess.run(executable: "/bin/launchctl", arguments: $0) },
                 cancelled: { false })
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

    func install(_ request: FirstInstallRequest) -> FirstInstallReceipt {
        var created: [OwnedFileSystemEntry] = []
        var operationLock: HelperOperationLock?
        defer { withExtendedLifetime(operationLock) {} }
        var registrationAttempted = false
        var registrationSucceeded = false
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
            operationLock = try HelperOperationLock(directory: tools)
            let label = installation.serviceLabel
            let bindingName = (installation.bindingDirectoryPath as NSString).lastPathComponent
            guard try !tools.exists(label), try !daemons.exists(label + ".plist"), try !support.exists(bindingName), try !isRegistered(label) else {
                throw FileSystemError.occupied
            }
            try Self.removeStagingDirectory(in: tools, installation: installation)
            let stage = try tools.makeDirectory("." + label + ".install", mode: 0o700)
            created.append(stage)
            let staging = try tools.child(stage.name)
            try staging.verify(restricted: true)
            let binary = try staging.write("helper", data: executable, mode: 0o500)
            try dependencies.validateStagedHelper(try OwnedDirectory.path(staging.fd) + "/helper", request.helper)
            let plist = try staging.write("daemon.plist", data: daemonPlist(installation), mode: 0o644)
            let bindingDirectory = try staging.makeDirectory("binding", mode: 0o700)
            let binding = try staging.child("binding")
            let identity = try binding.write("identity.json", data: JSONEncoder().encode(HelperTrustBinding(request: request)), mode: 0o600)
            try checkCancellation()
            try root.verify(); try library.verify(); try support.verify(); try daemons.verify(); try tools.verify()
            try binary.publish(to: tools, name: label)
            created.append(binary)
            try plist.publish(to: daemons, name: label + ".plist")
            created.append(plist)
            try bindingDirectory.publish(to: support, name: bindingName)
            created.append(bindingDirectory)
            created.append(identity)
            guard fsync(binding.fd) == 0, fsync(tools.fd) == 0, fsync(daemons.fd) == 0, fsync(support.fd) == 0 else {
                throw FileSystemError.failed
            }
            try checkCancellation()
            // Recheck registration immediately before the only launchd mutation.
            guard try !isRegistered(label) else { throw FileSystemError.occupied }
            registrationAttempted = true
            let status = try dependencies.launchctl(["bootstrap", "system", installation.daemonPath])
            guard status == 0 else { throw Failure.serviceRegistration }
            registrationSucceeded = true
            guard try isRegistered(label) else { throw Failure.serviceRegistration }
            try checkCancellation()
            guard stage.remove() else { return receipt(request, .rollbackIncomplete) }
            return receipt(request, .installed)
        } catch Failure.serviceRegistration {
            outcome = .failed
        } catch is FileWriteFailure {
            outcome = .failed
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
        var clean = true
        let stage = created.first { $0.name == "." + installation.serviceLabel + ".install" }
        let container = created.first { $0.name == "PrivilegedHelperTools" }
        for object in created.reversed() where object !== stage && object !== container {
            if !object.remove() { clean = false }
        }
        if let stage {
            do { try Self.removeStagingDirectory(in: stage.parent, installation: installation) }
            catch { clean = false }
        }
        if let container, !container.remove() { clean = false }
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

    private func daemonPlist(_ installation: HelperInstallation) throws -> Data {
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
