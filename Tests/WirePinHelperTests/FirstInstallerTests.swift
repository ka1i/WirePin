import Darwin
import Foundation
import Synchronization
import XCTest
import WirePinCore
@testable import WirePinHelper

final class FirstInstallerTests: XCTestCase {
    func testPostRegistrationCleanupFailureKeepsTheReplacementInstalled() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        let tools = fixture.helper.deletingLastPathComponent()
        defer { _ = chmod(tools.path, 0o700) }
        fixture.launch.onBootstrap.withLock { $0 = {
            // Backup entries remain removable within staging, but its parent refuses removal.
            XCTAssertEqual(chmod(tools.path, 0o500), 0)
        } }
        let dependencies = HelperInstallationTransaction.Dependencies(
            validateIdentity: { _ in }, executablePath: { fixture.source.path }, validateStagedHelper: { _, _ in },
            launchctl: { try fixture.launch.run($0) }, cancelled: { false },
            prepareRuntime: InstallFixture.prepareRuntime, verifyTunnelAbsence: { _ in })
        let outcome = HelperInstallationTransaction(rootDirectoryFD: fixture.rootFD,
            expectedOwner: getuid(), dependencies: dependencies).repair(fixture.request).outcome
        XCTAssertEqual(outcome, .rollbackIncomplete)
        XCTAssertTrue(fixture.launch.registered.withLock { $0 })
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.helper.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.daemon.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.binding.path))
    }

    func testRepairRetainsPreviousRollbackGenerationUntilRegistrationSucceeds() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        let manager = FileManager.default
        let stage = fixture.helper.deletingLastPathComponent()
            .appendingPathComponent("." + fixture.request.installation.serviceLabel + ".install")
        try manager.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let original = try Data(contentsOf: fixture.helper)
        try manager.moveItem(at: fixture.helper, to: stage.appendingPathComponent("old-helper"))
        let dependencies = HelperInstallationTransaction.Dependencies(
            validateIdentity: { _ in }, executablePath: { fixture.source.path }, validateStagedHelper: { _, _ in },
            launchctl: { try fixture.launch.run($0) }, cancelled: { false },
            prepareRuntime: InstallFixture.prepareRuntime, verifyTunnelAbsence: { _ in })
        let transaction = HelperInstallationTransaction(rootDirectoryFD: fixture.rootFD,
            expectedOwner: getuid(), dependencies: dependencies)
        fixture.launch.bootstrapFails.withLock { $0 = true }
        XCTAssertNotEqual(transaction.repair(fixture.request).outcome, .installed)
        let generations = try manager.contentsOfDirectory(at: stage.appendingPathComponent("previous"), includingPropertiesForKeys: nil)
        let backup = try XCTUnwrap(generations.first).appendingPathComponent("old-helper")
        XCTAssertEqual(try Data(contentsOf: backup), original)
        fixture.launch.bootstrapFails.withLock { $0 = false }
        XCTAssertEqual(transaction.repair(fixture.request).outcome, .installed)
        XCTAssertEqual(try Data(contentsOf: fixture.helper), original)
        XCTAssertFalse(manager.fileExists(atPath: stage.path))
    }

    func testRepairRetryPreservesOriginalsWhenPreparationFails() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        let manager = FileManager.default
        let stage = fixture.helper.deletingLastPathComponent()
            .appendingPathComponent("." + fixture.request.installation.serviceLabel + ".install")
        try manager.createDirectory(at: stage, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        let originals = [(fixture.helper, "old-helper"), (fixture.daemon, "old-daemon"), (fixture.binding, "old-identity")]
        let snapshots = try originals.map { try Data(contentsOf: $0.0) }
        // Model a previous repair exiting after moving originals into staging.
        for (target, backup) in originals { try manager.moveItem(at: target, to: stage.appendingPathComponent(backup)) }
        fixture.launch.registered.withLock { $0 = false }
        let dependencies = HelperInstallationTransaction.Dependencies(
            validateIdentity: { _ in }, executablePath: { fixture.source.path },
            validateStagedHelper: { _, _ in throw FileSystemError.failed },
            launchctl: { try fixture.launch.run($0) }, cancelled: { false },
            prepareRuntime: InstallFixture.prepareRuntime, verifyTunnelAbsence: { _ in })
        let outcome = HelperInstallationTransaction(rootDirectoryFD: fixture.rootFD,
            expectedOwner: getuid(), dependencies: dependencies).repair(fixture.request).outcome
        XCTAssertEqual(outcome, .failed)
        for (index, original) in originals.enumerated() {
            let restored = try? Data(contentsOf: original.0)
            let retained = try? Data(contentsOf: stage.appendingPathComponent(original.1))
            XCTAssertTrue(restored == snapshots[index] || retained == snapshots[index],
                          "Failed replacement preparation must retain or restore \(original.1)")
        }
    }

    func testConcurrentInstallCannotRemoveActivePrepublicationStage() throws {
        let fixture = try InstallFixture()
        let nestedOutcome = Mutex<FirstInstallOutcome?>(nil)
        let dependencies = HelperInstallationTransaction.Dependencies(
            validateIdentity: { _ in }, executablePath: { fixture.source.path },
            validateStagedHelper: { _, _ in nestedOutcome.withLock { $0 = fixture.install() } },
            launchctl: { try fixture.launch.run($0) }, cancelled: { false },
            prepareRuntime: InstallFixture.prepareRuntime, verifyTunnelAbsence: { _ in })
        let outcome = HelperInstallationTransaction(rootDirectoryFD: fixture.rootFD,
            expectedOwner: getuid(), dependencies: dependencies).install(fixture.request).outcome
        let second = nestedOutcome.withLock { $0 }
        XCTAssertEqual(outcome, .installed)
        XCTAssertEqual(second, .occupied)
    }

    func testPreparationFailureCleansRuntimeFilesThatFailedValidation() throws {
        let fixture = try InstallFixture()
        let outcome = fixture.install(prepareRuntime: { path in
            let file = URL(fileURLWithPath: path).appendingPathComponent("wg")
            try Data("unfinished runtime".utf8).write(to: file)
            guard chmod(file.path, 0o666) == 0 else { throw POSIXError(.EIO) }
            throw WireGuardRuntimeError.invalid
        })
        XCTAssertEqual(outcome, .failed)
        let stage = fixture.helper.deletingLastPathComponent()
            .appendingPathComponent("." + fixture.request.installation.serviceLabel + ".install")
        XCTAssertFalse(FileManager.default.fileExists(atPath: stage.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.helper.path))
        XCTAssertFalse(fixture.launch.bootstrapCalled.withLock { $0 })
    }

    func testInstallsRuntimeAlongsideHelper() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        let runtime = fixture.binding.deletingLastPathComponent().appendingPathComponent("tools")
        XCTAssertTrue(FileManager.default.fileExists(atPath: runtime.appendingPathComponent("manifest.json").path))
    }
    func testInstallsTrustedBinaryFixedPlistAndNamespaceBindingOnlyOnce() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        XCTAssertEqual(try Data(contentsOf: fixture.helper), Data("trusted executing binary".utf8))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: fixture.daemon), format: nil) as? [String: Any])
        XCTAssertEqual(plist["Label"] as? String, "com.ixayda.WirePin.helper.InstallProbe1")
        XCTAssertEqual(plist["ProgramArguments"] as? [String], ["/Library/PrivilegedHelperTools/com.ixayda.WirePin.helper.InstallProbe1", "--serve", "com.ixayda.WirePin.InstallProbe1"])
        XCTAssertEqual(plist["MachServices"] as? [String: Bool], ["com.ixayda.WirePin.helper.InstallProbe1": true])
        let binding = try HelperTrustBinding.decode(from: Data(contentsOf: fixture.binding))
        XCTAssertEqual(binding.app, fixture.request.app)
        XCTAssertEqual(binding.managedUID, 501)
        XCTAssertEqual(binding.revision, String(repeating: "a", count: 40))
        for (url, mode) in [(fixture.helper, 0o500), (fixture.daemon, 0o644), (fixture.binding, 0o600), (fixture.binding.deletingLastPathComponent(), 0o700)] {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, mode)
            XCTAssertEqual((attributes[.ownerAccountID] as? NSNumber)?.uint32Value, getuid())
        }
        XCTAssertEqual(fixture.install(), .occupied)
    }

    func testInstalledTargetsBlockWithoutOverwriting() throws {
        for target in ["helper", "daemon", "binding"] {
            let fixture = try InstallFixture()
            let url = switch target {
            case "helper": fixture.helper
            case "daemon": fixture.daemon
            default: fixture.binding.deletingLastPathComponent()
            }
            try Data("occupied".utf8).write(to: url)
            XCTAssertEqual(fixture.install(), .occupied, target)
            XCTAssertEqual(try Data(contentsOf: url), Data("occupied".utf8))
            XCTAssertFalse(fixture.launch.bootstrapCalled.withLock { $0 })
        }
        let fixture = try InstallFixture()
        fixture.launch.registered.withLock { $0 = true }
        XCTAssertEqual(fixture.install(), .occupied)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.helper.path))
    }

    func testFirstInstallClearsStaleStagingWithoutFollowingLinks() throws {
        for kind in ["directory", "file", "symlink"] {
            let fixture = try InstallFixture()
            let stage = fixture.helper.deletingLastPathComponent()
                .appendingPathComponent("." + fixture.request.installation.serviceLabel + ".install")
            let external = fixture.root.appendingPathComponent("unrelated")
            try Data("preserve".utf8).write(to: external)
            switch kind {
            case "directory":
                try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
                try Data("incomplete".utf8).write(to: stage.appendingPathComponent("unknown"))
                try FileManager.default.createSymbolicLink(at: stage.appendingPathComponent("external"), withDestinationURL: external)
            case "file": try Data("incomplete".utf8).write(to: stage)
            default: try FileManager.default.createSymbolicLink(at: stage, withDestinationURL: external)
            }
            XCTAssertEqual(fixture.install(), .installed, kind)
            var info = stat()
            XCTAssertNotEqual(lstat(stage.path, &info), 0, kind)
            XCTAssertEqual(try Data(contentsOf: external), Data("preserve".utf8), kind)
        }
    }

    func testExistingInstallationIsRejectedBeforeStagingCleanup() throws {
        for target in ["helper", "daemon", "binding", "service"] {
            let fixture = try InstallFixture()
            switch target {
            case "helper": try Data("existing".utf8).write(to: fixture.helper)
            case "daemon": try Data("existing".utf8).write(to: fixture.daemon)
            case "binding":
                try FileManager.default.createDirectory(at: fixture.binding.deletingLastPathComponent(), withIntermediateDirectories: false)
                try Data("existing".utf8).write(to: fixture.binding)
            default: fixture.launch.registered.withLock { $0 = true }
            }
            let stage = fixture.helper.deletingLastPathComponent()
                .appendingPathComponent("." + fixture.request.installation.serviceLabel + ".install")
            try Data("retained".utf8).write(to: stage)
            XCTAssertEqual(fixture.install(), .occupied, target)
            XCTAssertEqual(try Data(contentsOf: stage), Data("retained".utf8), target)
            XCTAssertFalse(fixture.launch.bootoutCalled.withLock { $0 }, target)
        }
    }

    func testConcurrentAttemptCannotEnterSameNamespace() throws {
        let fixture = try InstallFixture()
        let entered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        fixture.launch.onBootstrap.withLock { $0 = { entered.signal(); _ = resume.wait(timeout: .now() + 5) } }
        let result = Mutex<FirstInstallOutcome?>(nil)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { result.withLock { $0 = fixture.install() }; done.signal() }
        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(fixture.install(), .occupied)
        resume.signal()
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(result.withLock { $0 }, .installed)
    }

    func testRejectsIdentityBeforeFilesystemMutationAndCancellationCleansUp() throws {
        let rejected = try InstallFixture()
        rejected.rejectIdentity.withLock { $0 = true }
        XCTAssertEqual(rejected.install(), .rejected)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rejected.helper.path))
        let cancelled = try InstallFixture()
        cancelled.cancelled.withLock { $0 = true }
        XCTAssertEqual(cancelled.install(), .failed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelled.helper.path))
        XCTAssertFalse(cancelled.launch.bootstrapCalled.withLock { $0 })
    }

    func testUnsafeAncestorsSourceAndSymlinkTargetsAreRejected() throws {
        for mutation in ["owner", "mode", "symlink", "source"] {
            let fixture = try InstallFixture()
            var owner = getuid()
            switch mutation {
            case "owner": owner += 1
            case "mode": XCTAssertEqual(chmod(fixture.root.appendingPathComponent("Library").path, 0o777), 0)
            case "source": XCTAssertEqual(chmod(fixture.source.path, 0o777), 0)
            default:
                let parent = fixture.helper.deletingLastPathComponent()
                try FileManager.default.removeItem(at: parent)
                XCTAssertEqual(symlink(fixture.source.deletingLastPathComponent().path, parent.path), 0)
            }
            XCTAssertEqual(fixture.install(owner: owner), .rejected, mutation)
            XCTAssertFalse(fixture.launch.bootstrapCalled.withLock { $0 })
        }
        let fixture = try InstallFixture()
        XCTAssertEqual(symlink("/no/such/target", fixture.helper.path), 0)
        XCTAssertEqual(fixture.install(), .occupied)
    }

    func testFailedOrTimedOutBootstrapWithoutServiceRemovesOwnedFiles() throws {
        for timesOut in [false, true] {
            let fixture = try InstallFixture()
            fixture.launch.bootstrapFails.withLock { $0 = true }
            fixture.launch.bootstrapThrows.withLock { $0 = timesOut }
            XCTAssertEqual(fixture.install(), .failed)
            XCTAssertFalse(fixture.launch.bootoutCalled.withLock { $0 })
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.helper.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.daemon.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.binding.deletingLastPathComponent().path))
        }
    }

    func testFailedOrTimedOutBootstrapPreservesForeignRegistrationAndFiles() throws {
        for timesOut in [false, true] {
            let fixture = try InstallFixture()
            fixture.launch.bootstrapFails.withLock { $0 = true }
            fixture.launch.bootstrapThrows.withLock { $0 = timesOut }
            fixture.launch.onBootstrap.withLock { $0 = { [weak fixture] in
                // A different privileged process wins the label after our final absence probe.
                fixture?.launch.registered.withLock { $0 = true }
            } }
            XCTAssertEqual(fixture.install(), .rollbackIncomplete)
            XCTAssertFalse(fixture.launch.bootoutCalled.withLock { $0 })
            XCTAssertTrue(fixture.launch.registered.withLock { $0 })
            XCTAssertEqual(try Data(contentsOf: fixture.helper), Data("trusted executing binary".utf8))
            XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.daemon.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.binding.path))
            XCTAssertEqual(fixture.install(), .occupied)
        }
    }

    func testFailedStopPreservesFilesAndReportsIncompleteRollback() throws {
        let fixture = try InstallFixture()
        fixture.launch.onBootstrap.withLock { $0 = { [weak fixture] in fixture?.cancelled.withLock { $0 = true } } }
        fixture.launch.bootoutFails.withLock { $0 = true }
        XCTAssertEqual(fixture.install(), .rollbackIncomplete)
        XCTAssertTrue(fixture.launch.bootoutCalled.withLock { $0 })
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.helper.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.daemon.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.binding.path))
        fixture.cancelled.withLock { $0 = false }
        XCTAssertEqual(fixture.install(), .occupied)
    }

    func testCancellationAfterRegistrationStopsServiceAndRemovesOnlyOwnedFiles() throws {
        let fixture = try InstallFixture()
        fixture.launch.onBootstrap.withLock { $0 = { fixture.cancelled.withLock { $0 = true } } }
        XCTAssertEqual(fixture.install(), .failed)
        XCTAssertTrue(fixture.launch.bootoutCalled.withLock { $0 })
        XCTAssertFalse(fixture.launch.registered.withLock { $0 })
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.helper.path))
    }

    func testRollbackDoesNotDeleteReplacementAndReportsIncompleteCleanup() throws {
        let fixture = try InstallFixture()
        fixture.launch.bootstrapFails.withLock { $0 = true }
        fixture.launch.onBootstrap.withLock { $0 = {
            try! FileManager.default.moveItem(at: fixture.helper, to: fixture.root.appendingPathComponent("moved-helper"))
            try! Data("replacement".utf8).write(to: fixture.helper)
        } }
        XCTAssertEqual(fixture.install(), .rollbackIncomplete)
        XCTAssertEqual(try Data(contentsOf: fixture.helper), Data("replacement".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.daemon.path))
    }

    func testFailureRemovesNewEmptyHelperContainer() throws {
        let fixture = try InstallFixture()
        let container = fixture.helper.deletingLastPathComponent()
        try FileManager.default.removeItem(at: container)
        fixture.launch.bootstrapFails.withLock { $0 = true }
        XCTAssertEqual(fixture.install(), .failed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: container.path))
    }

    func testUnknownServiceStateFailsWithoutPublishingFiles() throws {
        let fixture = try InstallFixture()
        fixture.launch.queryFails.withLock { $0 = true }
        XCTAssertEqual(fixture.install(), .failed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.helper.path))
        XCTAssertFalse(fixture.launch.bootstrapCalled.withLock { $0 })
    }

    func testExtendedACLOnAncestorRejectsInstallation() throws {
        let fixture = try InstallFixture()
        var optionalACL = acl_init(1)
        var optionalEntry: acl_entry_t?
        XCTAssertEqual(acl_create_entry(&optionalACL, &optionalEntry), 0)
        let acl = try XCTUnwrap(optionalACL)
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        let entry = try XCTUnwrap(optionalEntry)
        XCTAssertEqual(acl_set_tag_type(entry, ACL_EXTENDED_ALLOW), 0)
        var qualifier = UUID(uuidString: "FFFFEEEE-DDDD-CCCC-BBBB-AAAA000001F5")!.uuid
        XCTAssertEqual(acl_set_qualifier(entry, &qualifier), 0)
        var permissions: acl_permset_t?
        XCTAssertEqual(acl_get_permset(entry, &permissions), 0)
        XCTAssertEqual(acl_add_perm(try XCTUnwrap(permissions), ACL_WRITE_DATA), 0)
        XCTAssertEqual(acl_set_file(fixture.root.appendingPathComponent("Library").path, ACL_TYPE_EXTENDED, acl), 0)
        XCTAssertEqual(fixture.install(), .rejected)
        XCTAssertFalse(fixture.launch.bootstrapCalled.withLock { $0 })
    }
}

final class InstallFixture: @unchecked Sendable {
    let root: URL
    let rootFD: Int32
    let source: URL
    let request: FirstInstallRequest
    let helper: URL
    let daemon: URL
    let binding: URL
    let launch = InstallLaunchFixture()
    let rejectIdentity = Mutex(false)
    let cancelled = Mutex(false)

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        for path in ["Library/PrivilegedHelperTools", "Library/LaunchDaemons", "Library/Application Support", "source"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        rootFD = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else { throw POSIXError(.EIO) }
        source = root.appendingPathComponent("source/helper")
        try Data("trusted executing binary".utf8).write(to: source)
        guard chmod(source.path, 0o500) == 0 else { throw POSIXError(.EIO) }
        request = try FirstInstallRequest(requestID: UUID(), managedUID: 501, appPath: "/Applications/WirePin.app",
            app: ExactCodeIdentity(signingIdentifier: "com.ixayda.WirePin.InstallProbe1", cdhash: String(repeating: "b", count: 40)),
            helper: ExactCodeIdentity(signingIdentifier: "com.ixayda.WirePin.helper", cdhash: String(repeating: "c", count: 40)), revision: String(repeating: "a", count: 40))
        helper = root.appendingPathComponent("Library/PrivilegedHelperTools/com.ixayda.WirePin.helper.InstallProbe1")
        daemon = root.appendingPathComponent("Library/LaunchDaemons/com.ixayda.WirePin.helper.InstallProbe1.plist")
        binding = root.appendingPathComponent("Library/Application Support/WirePin.InstallProbe1/identity.json")
    }

    func install(owner: uid_t? = nil,
                 prepareRuntime: @escaping @Sendable (String) throws -> Void = InstallFixture.prepareRuntime) -> FirstInstallOutcome {
        let fixture = self
        let source = self.source.path
        let launch = self.launch
        let dependencies = HelperInstallationTransaction.Dependencies(validateIdentity: { _ in
            if fixture.rejectIdentity.withLock({ $0 }) { throw HelperTrustError.codeIdentity }
        }, executablePath: { source }, validateStagedHelper: { _, _ in }, launchctl: { try launch.run($0) }, cancelled: { fixture.cancelled.withLock { $0 } }, prepareRuntime: prepareRuntime)
        return HelperInstallationTransaction(rootDirectoryFD: rootFD, expectedOwner: owner ?? getuid(), dependencies: dependencies).install(request).outcome
    }

    deinit { close(rootFD); try? FileManager.default.removeItem(at: root) }

    static func prepareRuntime(at path: String) throws {
        try Data("{}".utf8).write(to: URL(fileURLWithPath: path).appendingPathComponent("manifest.json"))
    }
}

final class InstallLaunchFixture: Sendable {
    let registered = Mutex(false)
    let bootstrapCalled = Mutex(false)
    let bootoutCalled = Mutex(false)
    let bootstrapFails = Mutex(false)
    let bootstrapThrows = Mutex(false)
    let bootoutFails = Mutex(false)
    let queryFails = Mutex(false)
    let onBootstrap = Mutex<(@Sendable () -> Void)?>(nil)
    func run(_ arguments: [String]) throws -> Int32 {
        switch arguments.first {
        case "print": return queryFails.withLock { $0 } ? 5 : (registered.withLock { $0 } ? 0 : 113)
        case "bootstrap":
            bootstrapCalled.withLock { $0 = true }
            onBootstrap.withLock { $0 }?()
            if bootstrapThrows.withLock({ $0 }) { throw BoundedProcess.Failure.failed }
            let failed = bootstrapFails.withLock { $0 }
            if !failed { registered.withLock { $0 = true } }
            return failed ? 5 : 0
        case "kickstart": return registered.withLock { $0 } ? 0 : 113
        case "bootout":
            bootoutCalled.withLock { $0 = true }
            if bootoutFails.withLock({ $0 }) { return 5 }
            registered.withLock { $0 = false }
            return 0
        default: return 64
        }
    }
}
