import Darwin
import Foundation
import Synchronization
import XCTest
import WirePinCore
@testable import WirePinHelper

final class HelperMaintenanceServiceTests: XCTestCase {
    func testInitialSetupDoesNotRequireStoppingExistingInterfaces() throws {
        let fixture = try InstallFixture()
        var dependencies = dependencies(fixture)
        dependencies.verifyTunnelAbsence = { _ in throw TunnelFailure.busy }
        let service = HelperMaintenanceService(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid(), dependencies: dependencies)
        let result = service.perform(.init(operation: .repair, authorization: fixture.request))
        XCTAssertEqual(result.outcome, .completed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.helper.path))
        XCTAssertFalse(fixture.launch.bootoutCalled.withLock { $0 })
    }

    func testRuntimeResidueStillRequiresIdleBeforeReplacement() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        for file in [fixture.helper, fixture.daemon, fixture.binding] {
            try FileManager.default.removeItem(at: file)
        }
        fixture.launch.registered.withLock { $0 = false }
        let manifest = fixture.binding.deletingLastPathComponent().appendingPathComponent("tools/manifest.json")
        let original = try Data(contentsOf: manifest)
        var dependencies = dependencies(fixture)
        dependencies.verifyTunnelAbsence = { _ in throw TunnelFailure.busy }
        let service = HelperMaintenanceService(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid(), dependencies: dependencies)
        let result = service.perform(.init(operation: .repair, authorization: fixture.request))
        XCTAssertEqual(result.outcome, .busy)
        XCTAssertEqual(try Data(contentsOf: manifest), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.helper.path))
    }

    func testUnifiedSetupInstallsWithOrWithoutStagingResidue() throws {
        for hasResidue in [false, true] {
            let fixture = try InstallFixture()
            let stage = fixture.helper.deletingLastPathComponent()
                .appendingPathComponent("." + fixture.request.installation.serviceLabel + ".install")
            if hasResidue { try Data("incomplete".utf8).write(to: stage) }
            let result = service(fixture).perform(.init(operation: .repair, authorization: fixture.request))
            XCTAssertEqual(result.outcome, .completed)
            XCTAssertEqual(result.report?.installation, .installed)
            XCTAssertEqual(result.report?.registration, .registered)
            XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.helper.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: stage.path))
        }
    }

    func testUnifiedSetupDoesNotTreatUnknownRegistrationAsAbsent() throws {
        let fixture = try InstallFixture()
        fixture.launch.queryFails.withLock { $0 = true }
        let stage = fixture.helper.deletingLastPathComponent()
            .appendingPathComponent("." + fixture.request.installation.serviceLabel + ".install")
        try Data("preserve".utf8).write(to: stage)
        let result = service(fixture).perform(.init(operation: .repair, authorization: fixture.request))
        XCTAssertEqual(result.outcome, .failed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.helper.path))
        XCTAssertEqual(try Data(contentsOf: stage), Data("preserve".utf8))
        XCTAssertFalse(fixture.launch.bootstrapCalled.withLock { $0 })
    }

    func testRepairRemovesIncompleteRuntimeResidue() throws {
        let fixture = try InstallFixture()
        let stage = fixture.helper.deletingLastPathComponent()
            .appendingPathComponent("." + fixture.request.installation.serviceLabel + ".install")
        let runtime = stage.appendingPathComponent("tools")
        try FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: true,
                                              attributes: [.posixPermissions: 0o700])
        let file = runtime.appendingPathComponent("wg")
        try Data("unfinished runtime".utf8).write(to: file)
        XCTAssertEqual(chmod(file.path, 0o666), 0)
        XCTAssertEqual(transaction(fixture).repair(try replacement(fixture)).outcome, .installed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stage.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.helper.path))
    }

    func testUnconfirmedRestartKeepsItsActionInTheJournal() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        let dependencies = HelperInstallationTransaction.Dependencies(validateIdentity: { _ in },
            executablePath: { fixture.source.path }, validateStagedHelper: { _, _ in }, launchctl: { arguments in
            if arguments.first == "kickstart" { return 1 }
            return try fixture.launch.run(arguments)
        }, cancelled: { false }, prepareRuntime: InstallFixture.prepareRuntime, verifyTunnelAbsence: { _ in })
        let service = HelperMaintenanceService(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid(), dependencies: dependencies)
        XCTAssertEqual(service.perform(.init(operation: .restart, authorization: fixture.request)).outcome, .unconfirmed)
        let journal = HelperEventJournal(path: fixture.binding.deletingLastPathComponent().path, owner: getuid())
        let entry = try XCTUnwrap(journal.read().last)
        XCTAssertEqual(entry.event, .stateUnconfirmed)
        XCTAssertEqual(entry.action, .restartHelper)
        XCTAssertTrue(entry.line.hasSuffix("重启助手结果未确认"))
    }

    func testRepairVerifiesIdleRuntimeWithoutStoppingTunnels() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        var dependencies = HelperInstallationTransaction.Dependencies(validateIdentity: { _ in },
            executablePath: { fixture.source.path }, validateStagedHelper: { _, _ in },
            launchctl: { try fixture.launch.run($0) }, cancelled: { false }, prepareRuntime: InstallFixture.prepareRuntime, verifyTunnelAbsence: { _ in })
        let stopped = Mutex(false)
        dependencies.stopTunnels = { _, runtimePath in
            guard let runtimePath, FileManager.default.fileExists(atPath: runtimePath + "/manifest.json") else { throw POSIXError(.ENOENT) }
            stopped.withLock { $0 = true }
        }
        let service = HelperInstallationTransaction(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid(), dependencies: dependencies)
        XCTAssertEqual(service.repair(try replacement(fixture)).outcome, .installed)
        XCTAssertFalse(stopped.withLock { $0 })
    }
    func testRestartPreservesRunningTunnel() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        var dependencies = dependencies(fixture)
        let live = Mutex(true)
        dependencies.stopTunnels = { _, _ in live.withLock { $0 = false } }
        let service = HelperMaintenanceService(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid(), dependencies: dependencies)
        XCTAssertEqual(service.perform(.init(operation: .restart, authorization: fixture.request)).outcome, .completed)
        XCTAssertTrue(live.withLock { $0 })
    }

    func testRepairWithLiveInterfacePreservesInstallation() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        let oldBinary = try Data(contentsOf: fixture.helper)
        let oldBinding = try Data(contentsOf: fixture.binding)
        var dependencies = dependencies(fixture)
        dependencies.verifyTunnelAbsence = { _ in throw TunnelFailure.busy }
        let transaction = HelperInstallationTransaction(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid(), dependencies: dependencies)
        XCTAssertNotEqual(transaction.repair(try replacement(fixture)).outcome, .installed)
        XCTAssertEqual(try Data(contentsOf: fixture.helper), oldBinary)
        XCTAssertEqual(try Data(contentsOf: fixture.binding), oldBinding)
        XCTAssertTrue(fixture.launch.registered.withLock { $0 })
    }

    func testRepairReplacesBindingAndBinaryButPreservesConfigurationRecords() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        let record = fixture.binding.deletingLastPathComponent().appendingPathComponent("records/wg0.json")
        try FileManager.default.createDirectory(at: record.deletingLastPathComponent(), withIntermediateDirectories: false)
        try Data("display name record".utf8).write(to: record)
        XCTAssertEqual(chmod(fixture.source.path, 0o700), 0)
        try Data("new trusted binary".utf8).write(to: fixture.source)
        XCTAssertEqual(chmod(fixture.source.path, 0o500), 0)
        let request = try replacement(fixture)
        XCTAssertEqual(transaction(fixture).repair(request).outcome, .installed)
        XCTAssertEqual(try Data(contentsOf: fixture.helper), Data("new trusted binary".utf8))
        XCTAssertEqual(try HelperTrustBinding.decode(from: Data(contentsOf: fixture.binding)).revision, request.revision)
        XCTAssertEqual(try Data(contentsOf: record), Data("display name record".utf8))
    }

    func testRepairDoesNotRequireLoadingAMissingRecoveryDirectory() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        try FileManager.default.removeItem(at: fixture.binding.deletingLastPathComponent())
        var dependencies = dependencies(fixture)
        dependencies.stopTunnels = { _, _ in throw TunnelFailure.unconfirmed }
        let verified = Mutex(false)
        dependencies.verifyTunnelAbsence = { path in
            XCTAssertTrue(FileManager.default.fileExists(atPath: path + "/manifest.json"))
            verified.withLock { $0 = true }
        }
        let transaction = HelperInstallationTransaction(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid(), dependencies: dependencies)
        XCTAssertEqual(transaction.repair(try replacement(fixture)).outcome, .installed)
        XCTAssertTrue(verified.withLock { $0 })
    }

    func testMissingRecoveryDirectoryWithLiveTunnelsCannotBeRebuilt() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        let binary = try Data(contentsOf: fixture.helper)
        try FileManager.default.removeItem(at: fixture.binding.deletingLastPathComponent())
        var dependencies = dependencies(fixture)
        dependencies.verifyTunnelAbsence = { _ in throw TunnelFailure.unconfirmed }
        let transaction = HelperInstallationTransaction(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid(), dependencies: dependencies)
        XCTAssertNotEqual(transaction.repair(try replacement(fixture)).outcome, .installed)
        XCTAssertEqual(try Data(contentsOf: fixture.helper), binary)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.binding.path))
    }

    func testRepairRecreatesEntireMissingIdentityDirectory() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        try FileManager.default.removeItem(at: fixture.binding.deletingLastPathComponent())
        let request = try replacement(fixture)
        XCTAssertEqual(transaction(fixture).repair(request).outcome, .installed)
        XCTAssertEqual(try HelperTrustBinding.decode(from: Data(contentsOf: fixture.binding)).revision, request.revision)
    }

    func testUninstallCleansValidatedTransactionResidueBeforeReinstall() throws {
        let fixture = try InstallFixture()
        fixture.launch.bootstrapThrows.withLock { $0 = true }
        fixture.launch.onBootstrap.withLock { $0 = { [weak fixture] in fixture?.launch.registered.withLock { $0 = true } } }
        XCTAssertEqual(fixture.install(), .rollbackIncomplete)
        XCTAssertEqual(service(fixture).perform(.init(operation: .uninstall, authorization: fixture.request)).outcome, .completed)
        fixture.launch.bootstrapThrows.withLock { $0 = false }
        fixture.launch.onBootstrap.withLock { $0 = nil }
        XCTAssertEqual(fixture.install(), .installed)
    }

    func testRepairRecoversValidatedTransactionResidue() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        let residue = fixture.helper.deletingLastPathComponent().appendingPathComponent("." + fixture.request.installation.serviceLabel + ".install")
        try FileManager.default.createDirectory(at: residue, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try Data("previous binding".utf8).write(to: residue.appendingPathComponent("old-identity"))
        XCTAssertEqual(service(fixture).perform(.init(operation: .inspect, authorization: fixture.request)).report?.installation, .needsRepair)
        XCTAssertEqual(transaction(fixture).repair(try replacement(fixture)).outcome, .installed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: residue.path))
    }

    func testStagingCleanupRemovesUnknownContentsWithoutFollowingLinks() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        let residue = fixture.helper.deletingLastPathComponent().appendingPathComponent("." + fixture.request.installation.serviceLabel + ".install")
        try FileManager.default.createDirectory(at: residue, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let unknown = residue.appendingPathComponent("unrecognized")
        try Data("temporary".utf8).write(to: unknown)
        let external = fixture.root.appendingPathComponent("unrelated")
        try Data("preserve".utf8).write(to: external)
        try FileManager.default.createSymbolicLink(at: residue.appendingPathComponent("link"), withDestinationURL: external)
        XCTAssertEqual(service(fixture).perform(.init(operation: .uninstall, authorization: fixture.request)).outcome, .completed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: residue.path))
        XCTAssertEqual(try Data(contentsOf: external), Data("preserve".utf8))
    }

    func testFailedBackupRestorationPreservesStaging() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        let oldBinary = try Data(contentsOf: fixture.helper)
        fixture.launch.bootstrapFails.withLock { $0 = true }
        fixture.launch.onBootstrap.withLock { $0 = {
            fixture.launch.onBootstrap.withLock { $0 = nil }
            do {
                try FileManager.default.moveItem(at: fixture.helper, to: fixture.root.appendingPathComponent("moved-helper"))
                try Data("replacement".utf8).write(to: fixture.helper)
            } catch { XCTFail("Unable to replace the published helper: \(error)") }
        } }
        XCTAssertEqual(transaction(fixture).repair(try replacement(fixture)).outcome, .rollbackIncomplete)
        let backup = fixture.helper.deletingLastPathComponent()
            .appendingPathComponent("." + fixture.request.installation.serviceLabel + ".install/old-helper")
        XCTAssertEqual(try Data(contentsOf: backup), oldBinary)
        XCTAssertEqual(try Data(contentsOf: fixture.helper), Data("replacement".utf8))
    }

    func testInspectionDetectsPermissionsThatPreventServiceStartup() throws {
        for target in ["identity", "helper"] {
            let fixture = try InstallFixture()
            XCTAssertEqual(fixture.install(), .installed)
            XCTAssertEqual(chmod(target == "identity" ? fixture.binding.path : fixture.helper.path, target == "identity" ? 0o644 : 0o400), 0)
            let report = service(fixture).perform(.init(operation: .inspect, authorization: fixture.request)).report
            XCTAssertEqual(report?.installation, .needsRepair)
        }
    }

    func testDamagedPlistDoesNotTurnMatchingIdentityIntoMismatch() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        XCTAssertEqual(chmod(fixture.daemon.path, 0o600), 0)
        try Data("corrupted plist".utf8).write(to: fixture.daemon)
        let result = service(fixture).perform(.init(operation: .inspect, authorization: fixture.request))
        XCTAssertEqual(result.report?.installation, .needsRepair)
        XCTAssertEqual(result.report?.identityMatches, true)
    }

    func testFailedRepairRestoresOriginalFiles() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        let oldBinary = try Data(contentsOf: fixture.helper)
        let oldBinding = try Data(contentsOf: fixture.binding)
        fixture.launch.bootstrapFails.withLock { $0 = true }
        XCTAssertEqual(transaction(fixture).repair(try replacement(fixture)).outcome, .rollbackIncomplete)
        XCTAssertEqual(try Data(contentsOf: fixture.helper), oldBinary)
        XCTAssertEqual(try Data(contentsOf: fixture.binding), oldBinding)
    }

    func testUninstallPreservesRecordsAndAllowsReinstallation() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        let record = fixture.binding.deletingLastPathComponent().appendingPathComponent("records/wg0.json")
        try FileManager.default.createDirectory(at: record.deletingLastPathComponent(), withIntermediateDirectories: false)
        try Data("retained".utf8).write(to: record)
        let result = service(fixture).perform(HelperMaintenanceRequest(operation: .uninstall, authorization: fixture.request))
        XCTAssertEqual(result.outcome, .completed)
        XCTAssertEqual(result.report?.installation, .absent)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.helper.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.daemon.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.binding.path))
        XCTAssertEqual(try Data(contentsOf: record), Data("retained".utf8))
        XCTAssertEqual(fixture.install(), .installed)
        XCTAssertEqual(try Data(contentsOf: record), Data("retained".utf8))
    }

    func testUnknownRegistrationNeverPermitsRemoval() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        fixture.launch.queryFails.withLock { $0 = true }
        let result = service(fixture).perform(HelperMaintenanceRequest(operation: .uninstall, authorization: fixture.request))
        XCTAssertNotEqual(result.outcome, .completed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.helper.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.binding.path))
    }

    func testInspectionDoesNotMutateAndDoesNotCallMissingAnUnknownService() throws {
        let fixture = try InstallFixture()
        fixture.launch.queryFails.withLock { $0 = true }
        let result = service(fixture).perform(HelperMaintenanceRequest(operation: .inspect, authorization: fixture.request))
        XCTAssertEqual(result.outcome, .completed)
        XCTAssertEqual(result.report?.registration, .unknown)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.binding.deletingLastPathComponent().path))
    }

    func testUnsafeInstallationStillProducesReadOnlyDiagnostic() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        XCTAssertEqual(chmod(fixture.binding.deletingLastPathComponent().path, 0o777), 0)
        let result = service(fixture).perform(.init(operation: .inspect, authorization: fixture.request))
        XCTAssertEqual(result.outcome, .completed)
        XCTAssertEqual(result.report?.installation, .needsRepair)
        XCTAssertEqual(result.report?.registration, .registered)
    }

    func testIncompleteInstallationCanBeRepaired() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        try FileManager.default.removeItem(at: fixture.daemon)
        let inspection = service(fixture).perform(.init(operation: .inspect, authorization: fixture.request))
        XCTAssertEqual(inspection.report?.installation, .needsRepair)
        XCTAssertEqual(transaction(fixture).repair(try replacement(fixture)).outcome, .installed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.daemon.path))
    }

    func testRevokedAuthorizationPreventsAllMaintenance() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        fixture.rejectIdentity.withLock { $0 = true }
        let result = service(fixture).perform(HelperMaintenanceRequest(operation: .uninstall, authorization: fixture.request))
        XCTAssertEqual(result.outcome, .rejected)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.helper.path))
    }

    func testRestartRequiresMatchingFilesAndConfirmedRegistration() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        let result = service(fixture).perform(.init(operation: .restart, authorization: fixture.request))
        XCTAssertEqual(result.outcome, .completed)
        XCTAssertEqual(result.report?.registration, .registered)
        XCTAssertEqual(service(fixture).perform(.init(operation: .restart, authorization: try replacement(fixture))).outcome, .rejected)
    }

    func testMutationIsBusyWhileAConfigurationOperationHoldsSharedLock() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        let fd = open(fixture.helper.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY)
        let directory = try OwnedDirectory(fd: fd, owner: getuid())
        let operation = try HelperOperationLock(directory: directory, exclusive: false)
        XCTAssertEqual(service(fixture).perform(.init(operation: .uninstall, authorization: fixture.request)).outcome, .busy)
        withExtendedLifetime(operation) {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.helper.path))
    }

    func testConfigurationReadCannotOverlapMaintenanceLock() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        let directory = try OwnedDirectory(fd: open(fixture.helper.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY), owner: getuid())
        let operation = try HelperOperationLock(directory: directory, exclusive: true)
        let store = ConfigurationStore(installation: fixture.request.installation, rootDirectoryFD: fixture.rootFD, expectedOwner: getuid())
        XCTAssertThrowsError(try store.list())
        withExtendedLifetime(operation) {}
    }

    func testFailedStopAndUnsafeFileNeverDeleteInstalledFiles() throws {
        for unsafe in [false, true] {
            let fixture = try InstallFixture()
            XCTAssertEqual(fixture.install(), .installed)
            if unsafe { XCTAssertEqual(chmod(fixture.daemon.path, 0o666), 0) }
            else { fixture.launch.bootoutFails.withLock { $0 = true } }
            XCTAssertNotEqual(service(fixture).perform(.init(operation: .uninstall, authorization: fixture.request)).outcome, .completed)
            XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.helper.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.binding.path))
        }
    }

    func testJournalIsBoundedAndDiagnosticOnlyReadsFixedEvents() throws {
        let fixture = try InstallFixture()
        XCTAssertEqual(fixture.install(), .installed)
        let directory = try OwnedDirectory(fd: open(fixture.binding.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY), owner: getuid())
        for _ in 0..<40 { try HelperDiagnosticJournal.append(.started, in: directory) }
        XCTAssertEqual(try HelperDiagnosticJournal.read(in: directory).count, 32)
        let report = service(fixture).perform(.init(operation: .inspect, authorization: fixture.request)).report
        XCTAssertEqual(report?.events, Array(repeating: .started, count: 32))
    }

    private func replacement(_ fixture: InstallFixture) throws -> FirstInstallRequest {
        try FirstInstallRequest(requestID: UUID(), managedUID: fixture.request.managedUID,
            appPath: fixture.request.appPath, app: fixture.request.app,
            helper: fixture.request.helper, revision: String(repeating: "d", count: 40))
    }

    private func dependencies(_ fixture: InstallFixture) -> HelperInstallationTransaction.Dependencies {
        .init(validateIdentity: { _ in
            if fixture.rejectIdentity.withLock({ $0 }) { throw HelperTrustError.codeIdentity }
        }, executablePath: { fixture.source.path }, validateStagedHelper: { _, _ in },
        launchctl: { try fixture.launch.run($0) }, cancelled: { fixture.cancelled.withLock { $0 } }, prepareRuntime: InstallFixture.prepareRuntime, verifyTunnelAbsence: { _ in })
    }

    private func transaction(_ fixture: InstallFixture) -> HelperInstallationTransaction {
        HelperInstallationTransaction(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid(), dependencies: dependencies(fixture))
    }

    private func service(_ fixture: InstallFixture) -> HelperMaintenanceService {
        HelperMaintenanceService(rootDirectoryFD: fixture.rootFD, expectedOwner: getuid(), dependencies: dependencies(fixture))
    }
}
