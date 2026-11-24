import Darwin
import Foundation
import WirePinCore

/// Runs from the trusted bundled executable, independently of the installed daemon's XPC interface.
struct HelperMaintenanceService {
    private let rootDirectoryFD: Int32?
    private let expectedOwner: uid_t
    private let dependencies: HelperInstallationTransaction.Dependencies

    init() { rootDirectoryFD = nil; expectedOwner = 0; dependencies = .live }
    init(rootDirectoryFD: Int32, expectedOwner: uid_t, dependencies: HelperInstallationTransaction.Dependencies) {
        self.rootDirectoryFD = rootDirectoryFD; self.expectedOwner = expectedOwner; self.dependencies = dependencies
    }

    func perform(_ request: HelperMaintenanceRequest) -> HelperMaintenanceReceipt {
        let result = execute(request)
        if request.operation != .inspect, result.outcome != .rejected, result.outcome != .busy,
           let binding = try? directories(request.authorization.installation).binding {
            let event: HelperDiagnosticEvent = result.outcome == .completed
                ? (request.operation == .repair ? .repaired : request.operation == .restart ? .restarted : .uninstalled) : .failed
            try? HelperDiagnosticJournal.append(event, in: binding)
            let activity: LogEvent
            if result.outcome == .completed {
                activity = switch request.operation {
                case .repair: .helperRepaired
                case .restart: .helperRestarted
                case .uninstall: .helperUninstalled
                case .inspect: .maintenance
                }
            } else {
                activity = result.outcome == .unconfirmed || result.outcome == .rollbackIncomplete ? .stateUnconfirmed : .operationFailed
            }
            if let path = try? OwnedDirectory.path(binding.fd) {
                let action: LogAction? = switch request.operation {
                case .repair: .repairHelper
                case .restart: .restartHelper
                case .uninstall: .uninstallHelper
                case .inspect: nil
                }
                HelperEventJournal(path: path, owner: expectedOwner).record(activity, action: action)
            }
        }
        return result
    }

    private func execute(_ request: HelperMaintenanceRequest) -> HelperMaintenanceReceipt {
        let authorization = request.authorization
        func receipt(_ outcome: HelperMaintenanceOutcome, _ report: HelperDiagnosticReport? = nil) -> HelperMaintenanceReceipt {
            HelperMaintenanceReceipt(requestID: authorization.requestID, operation: request.operation, outcome: outcome, report: report)
        }
        do {
            try dependencies.validateIdentity(authorization)
            guard !dependencies.cancelled() else { return receipt(.unconfirmed) }
            if request.operation == .repair {
                let transaction = rootDirectoryFD.map {
                    HelperInstallationTransaction(rootDirectoryFD: $0, expectedOwner: expectedOwner, dependencies: dependencies)
                } ?? HelperInstallationTransaction()
                let result = transaction.repair(authorization)
                let outcome: HelperMaintenanceOutcome = switch result.outcome {
                case .installed: .completed
                case .occupied: .busy
                case .rejected: .rejected
                case .rollbackIncomplete: .rollbackIncomplete
                case .failed: .failed
                }
                return receipt(outcome, try? inspect(authorization))
            }
            let directories: Directories
            do { directories = try self.directories(authorization.installation) }
            catch {
                guard request.operation == .inspect else { throw error }
                return receipt(.completed, HelperDiagnosticReport(installation: .needsRepair,
                    registration: registration(authorization.installation), identityMatches: false))
            }
            let lock = try directories.tools.map { try HelperOperationLock(directory: $0, exclusive: request.operation != .inspect) }
            defer { withExtendedLifetime(lock) {} }
            if request.operation == .inspect { return receipt(.completed, snapshot(authorization, directories)) }
            let registration = registration(authorization.installation)
            guard registration != .unknown else { return receipt(.unconfirmed, snapshot(authorization, directories)) }
            if request.operation == .restart {
                let report = snapshot(authorization, directories)
                guard report.identityMatches == true, report.installation == .installed else { return receipt(.rejected, report) }
                let installation = authorization.installation
                let arguments = registration == .registered
                    ? ["kickstart", "-k", "system/" + installation.serviceLabel]
                    : ["bootstrap", "system", installation.daemonPath]
                guard try dependencies.launchctl(arguments) == 0,
                      self.registration(installation) == .registered else { return receipt(.unconfirmed, snapshot(authorization, directories)) }
                return receipt(.completed, snapshot(authorization, directories))
            }
            // Pin and validate all removal targets before stopping or deleting anything.
            let targets = try entries(authorization.installation, directories)
            try dependencies.stopTunnels(authorization.installation, nil)
            if registration == .registered {
                guard try dependencies.launchctl(["bootout", "system/" + authorization.installation.serviceLabel]) == 0,
                      self.registration(authorization.installation) == .absent else { return receipt(.unconfirmed, snapshot(authorization, directories)) }
            }
            guard !dependencies.cancelled() else { return receipt(.unconfirmed, snapshot(authorization, directories)) }
            var removed = true
            for entry in targets { if !entry.remove() || fsync(entry.parent.fd) != 0 { removed = false } }
            if let tools = directories.tools {
                do { try HelperInstallationTransaction.removeStagingDirectory(in: tools, installation: authorization.installation) }
                catch { removed = false }
            }
            let report = snapshot(authorization, directories)
            return receipt(removed && report.installation == .absent ? .completed : .unconfirmed, report)
        } catch HelperOperationLock.Failure.busy { return receipt(.busy) }
        catch FileSystemError.unsafe { return receipt(.rejected) }
        catch HelperTrustError.codeIdentity { return receipt(.rejected) }
        catch { return receipt(.unconfirmed) }
    }

    private struct Directories {
        let tools: OwnedDirectory?
        let daemons: OwnedDirectory?
        let binding: OwnedDirectory?
    }

    private func directories(_ installation: HelperInstallation) throws -> Directories {
        let fd = rootDirectoryFD.map { fcntl($0, F_DUPFD_CLOEXEC, 0) } ?? open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw FileSystemError.unsafe }
        let root = try OwnedDirectory(fd: fd, owner: expectedOwner)
        let library = try root.child("Library")
        func optional(_ parent: OwnedDirectory, _ name: String) throws -> OwnedDirectory? {
            try parent.exists(name) ? parent.child(name) : nil
        }
        let support = try optional(library, "Application Support")
        let binding = try support.flatMap { try optional($0, (installation.bindingDirectoryPath as NSString).lastPathComponent) }
        try binding?.verify(restricted: true)
        return try Directories(tools: optional(library, "PrivilegedHelperTools"), daemons: optional(library, "LaunchDaemons"), binding: binding)
    }

    private func inspect(_ request: FirstInstallRequest) throws -> HelperDiagnosticReport {
        let directories = try directories(request.installation)
        let lock = try directories.tools.map { try HelperOperationLock(directory: $0, exclusive: false) }
        defer { withExtendedLifetime(lock) {} }
        return snapshot(request, directories)
    }

    private func registration(_ installation: HelperInstallation) -> HelperRegistration {
        switch try? dependencies.launchctl(["print", "system/" + installation.serviceLabel]) {
        case 0: .registered
        case 113: .absent
        default: .unknown
        }
    }

    private func entries(_ installation: HelperInstallation, _ directories: Directories) throws -> [OwnedFileSystemEntry] {
        var result: [OwnedFileSystemEntry] = []
        for (parent, name) in [(directories.tools, installation.serviceLabel), (directories.daemons, installation.serviceLabel + ".plist"), (directories.binding, "identity.json")] {
            if let parent, try parent.exists(name) {
                try parent.validateFile(name)
                result.append(try OwnedFileSystemEntry(parent: parent, name: name, directory: false))
            }
        }
        if let binding = directories.binding, try binding.exists("tools") {
            result += try WireGuardRuntimeInstaller.entries(in: binding, name: "tools")
        }
        return result
    }

    private func snapshot(_ request: FirstInstallRequest, _ directories: Directories) -> HelperDiagnosticReport {
        let installation = request.installation
        let registration = registration(installation)
        let events = directories.binding.flatMap { try? HelperDiagnosticJournal.read(in: $0) } ?? []
        do {
            let helperExists = try directories.tools?.exists(installation.serviceLabel) ?? false
            let daemonExists = try directories.daemons?.exists(installation.serviceLabel + ".plist") ?? false
            let identityExists = try directories.binding?.exists("identity.json") ?? false
            let residueExists = try directories.tools?.exists("." + installation.serviceLabel + ".install") ?? false
            if !helperExists && !daemonExists && !identityExists && !residueExists {
                return HelperDiagnosticReport(installation: registration == .absent ? .absent : (registration == .unknown ? .unknown : .needsRepair), registration: registration, events: events)
            }
            let binding = directories.binding.flatMap { directory in
                try? HelperTrustBinding.decode(from: directory.read("identity.json", maximumBytes: 16_384, mode: 0o600))
            }
            var identityMatches: Bool?
            if helperExists, let tools = directories.tools, let binding {
                let bindingMatches = binding.app == request.app && binding.helper == request.helper && binding.managedUID == request.managedUID && binding.revision == request.revision
                if !bindingMatches { identityMatches = false }
                else {
                    do {
                        try tools.validateFile(installation.serviceLabel, mode: 0o500)
                        try dependencies.validateStagedHelper(try OwnedDirectory.path(tools.fd) + "/" + installation.serviceLabel, request.helper)
                        identityMatches = true
                    } catch HelperTrustError.codeIdentity { identityMatches = false }
                    catch { identityMatches = nil }
                }
            }
            var plistMatches = false
            if daemonExists, let daemons = directories.daemons,
               let data = try? daemons.read(installation.serviceLabel + ".plist", maximumBytes: 16_384),
               let actual = try? PropertyListSerialization.propertyList(from: data, format: nil) as? NSDictionary,
               let expected = try? PropertyListSerialization.propertyList(from: HelperInstallationTransaction.daemonPlist(installation), format: nil) as? NSDictionary {
                plistMatches = actual == expected
            }
            let engine = TunnelEngine(installation: installation, lockOperations: false)
            let running = try? engine.discover(store: ConfigurationStore(installation: installation, lockOperations: false)).map(\.name)
            let commands = (try? HelperEventJournal(path: installation.bindingDirectoryPath, owner: expectedOwner).read())?.compactMap(\.diagnostic) ?? []
            return HelperDiagnosticReport(installation: !residueExists && helperExists && identityExists && plistMatches && identityMatches == true ? .installed : .needsRepair,
                                          registration: registration, identityMatches: identityMatches, installedRevision: binding?.revision, events: events,
                                          runtimeVersions: directories.binding.flatMap { directory in
                                              guard let path = try? OwnedDirectory.path(directory.fd) else { return nil }
                                              return try? WireGuardRuntime.load(directory: URL(fileURLWithPath: path + "/tools"), owner: expectedOwner).versions
                                          }, runningInterfaces: running, commands: commands)
        } catch {
            return HelperDiagnosticReport(installation: .unknown, registration: registration, events: events)
        }
    }
}
