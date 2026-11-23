import Darwin
import Foundation
import Testing
import Synchronization
import WirePinCore
@testable import WirePinHelper

struct ConfigurationManagementTests {
    @Test func deletionSyncFailureReportsUnconfirmedWithoutRestoringHistory() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let syncFails = Mutex(false)
        let store = fixture.store { fd in syncFails.withLock { $0 } ? false : fsync(fd) == 0 }
        let name = try InterfaceName("wg0")
        let imported = try store.importConfiguration(fixture.source, name: name)
        let persisted = Mutex<TunnelSnapshot?>(nil)
        let tunnels = TunnelService(environment: .init(
            load: { .init(accumulatedSeconds: ["wg0": 42, "wg1": 9]) },
            save: { snapshot in persisted.withLock { $0 = snapshot } }, source: { _ in Data() },
            start: { _, _, _ in "unused" }, stop: { _ in }, running: { _ in false }))
        let boot = UUID()
        let service = ConfigurationService(store: store, bootSessionID: boot, now: { 1 },
            deleteConfiguration: { name, body in try tunnels.deleteConfiguration(name, body: body) })
        let request = ConfigurationRequest(requestID: UUID(),
            deadline: try RequestDeadline.after(nanoseconds: 100, from: ContinuousInstant(bootSessionID: boot, continuousNanoseconds: 1)),
            operation: .delete(name, expectedRevision: imported.revision))
        syncFails.withLock { $0 = true }
        let response = try ConfigurationCodec.decodeReply(service.handle(ConfigurationCodec.encodeRequest(request)))
        #expect(response.outcome == .failure(.unconfirmed))
        #expect(!FileManager.default.fileExists(atPath: fixture.file("wg0.conf").path))
        #expect(try fixture.store().list().configurations.isEmpty)
        #expect(tunnels.snapshot().accumulatedSeconds == ["wg1": 9])
        #expect(persisted.withLock { $0?.accumulatedSeconds } == ["wg1": 9])
    }

    @Test func reimportRecoversMetadataLeftBeforeConfigurationPublication() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let name = try InterfaceName("audit0")
        let displayName = try ConfigurationDisplayName("Audit import")
        let records = fixture.root.appendingPathComponent("Library/Application Support/WirePin/records")
        let metadata = records.appendingPathComponent("audit0.json")
        var committedMetadata: Data?
        var validations = 0
        // Capture real persisted bytes at the pre-configuration commit boundary.
        // Recreate that snapshot after unwinding to model abrupt process exit
        // without terminating the test runner or executing a system helper.
        #expect(throws: ConfigurationFailureCode.unauthorized) {
            try fixture.store().importConfiguration(fixture.source, name: name, displayName: displayName) {
                validations += 1
                if validations == 3 {
                    committedMetadata = try Data(contentsOf: metadata)
                    throw ConfigurationFailureCode.unauthorized
                }
            }
        }
        let snapshot = try #require(committedMetadata)
        try FileManager.default.createDirectory(at: records, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try snapshot.write(to: metadata)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: metadata.path)
        #expect(!FileManager.default.fileExists(atPath: fixture.file("audit0.conf").path))
        let list = try fixture.store().list()
        #expect(list.configurations.isEmpty)
        #expect(list.unavailableCount == 0)
        let imported = try fixture.store().importConfiguration(fixture.source, name: name, displayName: displayName)
        #expect(try fixture.store().list().configurations == [imported])
        #expect(try Data(contentsOf: fixture.file("audit0.conf")) == fixture.source)
    }

    @Test func displayNameConflictsHaveADistinctFailureAcrossTheServiceBoundary() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let store = fixture.store(), boot = UUID()
        _ = try store.importConfiguration(fixture.source, name: InterfaceName("wg0"), displayName: ConfigurationDisplayName("Office"))
        let second = try store.importConfiguration(fixture.source, name: InterfaceName("wg1"), displayName: ConfigurationDisplayName("Home"))
        let service = ConfigurationService(store: store, bootSessionID: boot, now: { 1 })
        let deadline = try RequestDeadline.after(nanoseconds: 100, from: ContinuousInstant(bootSessionID: boot, continuousNanoseconds: 1))
        let operations: [ConfigurationOperation] = [
            .importConfiguration(try InterfaceName("wg2"), fixture.source, displayName: try ConfigurationDisplayName("office")),
            .rename(second.interfaceName, displayName: try ConfigurationDisplayName("OFFICE"), expectedRevision: second.revision)
        ]
        for operation in operations {
            let request = ConfigurationRequest(requestID: UUID(), deadline: deadline, operation: operation)
            let reply = try ConfigurationCodec.decodeReply(service.handle(ConfigurationCodec.encodeRequest(request)))
            guard case .failure(let failure) = reply.outcome else { Issue.record("Duplicate display name was accepted"); continue }
            #expect(failure.rawValue == "displayNameConflict")
        }
        #expect(try store.list().configurations.count == 2)
        #expect(try store.details(second.interfaceName).configuration.displayName.value == "Home")
    }

    @Test func displayNamesAreUniqueAcrossImportAndRename() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let store = fixture.store()
        _ = try store.importConfiguration(fixture.source, name: InterfaceName("wg0"), displayName: ConfigurationDisplayName("Office"))
        #expect(throws: ConfigurationFailureCode.displayNameConflict) {
            try store.importConfiguration(fixture.source, name: InterfaceName("wg1"), displayName: ConfigurationDisplayName("office"))
        }
        let second = try store.importConfiguration(fixture.source, name: InterfaceName("wg2"), displayName: ConfigurationDisplayName("Home"))
        #expect(throws: ConfigurationFailureCode.displayNameConflict) {
            try store.rename(second.interfaceName, displayName: ConfigurationDisplayName("OFFICE"), expectedRevision: second.revision)
        }
        #expect(try store.list().configurations.count == 2)
        #expect(try store.details(second.interfaceName).configuration.displayName.value == "Home")
    }

    @Test func managedMalformedSourceCanBeReadForRepairButNotExecuted() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let store = fixture.store(), name = try InterfaceName("wg0")
        _ = try store.importConfiguration(fixture.source, name: name, displayName: ConfigurationDisplayName("Office"))
        let malformed = Data("[Interface]\nPrivateKey = broken\n".utf8)
        try malformed.write(to: fixture.file("wg0.conf"))
        let raw = try store.source(name)
        #expect(raw.source == malformed)
        #expect(raw.revision == ConfigurationRevision.digest(malformed))
        #expect(try store.readSource(name) == malformed)
        #expect(throws: ConfigurationParseError.self) { try ConfigurationRuntimeSource.render(malformed) }
        #expect(throws: ConfigurationFailureCode.invalidConfiguration) { try store.details(name) }
        let row = try #require(store.list().unavailableConfigurations.first)
        #expect(row.repairReference?.displayName.value == "Office")
        #expect(row.repairReference?.interfaceName == name)
        #expect(row.repairReference?.revision == raw.revision)
        #expect(throws: ConfigurationFailureCode.configurationConflict) {
            try store.save(name, source: fixture.source, expectedRevision: ConfigurationRevision.digest(fixture.source))
        }
        #expect(throws: ConfigurationFailureCode.invalidConfiguration) {
            try store.save(name, source: malformed, expectedRevision: raw.revision)
        }
        let repaired = try store.save(name, source: fixture.source, expectedRevision: raw.revision)
        #expect(try store.list().configurations == [repaired])
        #expect(try store.list().unavailableConfigurations.isEmpty)
    }

    @Test func malformedSourceDeletionStillStopsAndRechecksRevision() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let store = fixture.store(), name = try InterfaceName("wg0"), boot = UUID()
        _ = try store.importConfiguration(fixture.source, name: name)
        let malformed = Data("broken".utf8)
        try malformed.write(to: fixture.file("wg0.conf"))
        let reference = try #require(store.list().unavailableConfigurations.first?.repairReference)
        let service = ConfigurationService(store: store, bootSessionID: boot, now: { 1 }, deleteConfiguration: { requested, body in
            #expect(requested == name)
            try body()
            #expect(!FileManager.default.fileExists(atPath: fixture.file("wg0.conf").path))
        })
        let deadline = try RequestDeadline.after(nanoseconds: 100, from: ContinuousInstant(bootSessionID: boot, continuousNanoseconds: 1))
        let stale = ConfigurationRequest(requestID: UUID(), deadline: deadline, operation: .delete(name, expectedRevision: ConfigurationRevision.digest(fixture.source)))
        #expect(try ConfigurationCodec.decodeReply(service.handle(ConfigurationCodec.encodeRequest(stale))).outcome == .failure(.configurationConflict))
        #expect(try Data(contentsOf: fixture.file("wg0.conf")) == malformed)
        let current = ConfigurationRequest(requestID: UUID(), deadline: deadline, operation: .delete(name, expectedRevision: reference.revision))
        #expect(try ConfigurationCodec.decodeReply(service.handle(ConfigurationCodec.encodeRequest(current))).outcome == .deleted(name))
        #expect(try store.list().unavailableConfigurations.isEmpty)
    }

    @Test func unsafeOrNonUTF8FilesHaveNoRepairReference() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let store = fixture.store(), name = try InterfaceName("wg0")
        _ = try store.importConfiguration(fixture.source, name: name)
        try Data([0xff]).write(to: fixture.file("wg0.conf"))
        #expect(try store.list().unavailableConfigurations.first?.repairReference == nil)
        #expect(throws: (any Error).self) { try store.source(name) }
        try FileManager.default.removeItem(at: fixture.file("wg0.conf"))
        let outside = fixture.root.appendingPathComponent("outside")
        try Data("broken".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: fixture.file("wg0.conf"), withDestinationURL: outside)
        #expect(try store.list().unavailableConfigurations.first?.repairReference == nil)
        #expect(throws: ConfigurationFailureCode.storageUnavailable) { try store.source(name) }
    }

    @Test func renameChangesOnlyMetadataAndSourceReadsPreserveBytes() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let store = fixture.store()
        let name = try InterfaceName("wg0")
        let original = try store.importConfiguration(fixture.source, name: name)
        let renamed = try store.rename(name, displayName: ConfigurationDisplayName("办公室"), expectedRevision: original.revision)
        #expect(renamed.displayName.value == "办公室")
        #expect(renamed.revision == original.revision)
        #expect(try store.readSource(name) == fixture.source)
        #expect(try store.configurationURL(name).resolvingSymlinksInPath() == fixture.file("wg0.conf").resolvingSymlinksInPath())
        #expect(try fixture.store().list().configurations == [renamed])
    }

    @Test func externalEditBeforeSaveRejectsStaleRevisionAndPreservesExternalBytes() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let store = fixture.store(), name = try InterfaceName("wg0")
        let original = try store.importConfiguration(fixture.source, name: name)
        let external = fixture.source + Data("\n# external\n".utf8)
        try external.write(to: fixture.file("wg0.conf"))
        #expect(throws: ConfigurationFailureCode.configurationConflict) {
            try store.save(name, source: fixture.source + Data("\n# draft\n".utf8), expectedRevision: original.revision)
        }
        #expect(try store.readSource(name) == external)
    }

    @Test func externalEditAtCommitBoundaryRejectsSaveAndCleansTemporaryFile() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let store = fixture.store(), name = try InterfaceName("wg0")
        let original = try store.importConfiguration(fixture.source, name: name)
        let external = fixture.source + Data("\n# concurrent edit\n".utf8)
        var checks = 0
        #expect(throws: ConfigurationFailureCode.configurationConflict) {
            try store.save(name, source: fixture.source + Data("\n# draft\n".utf8), expectedRevision: original.revision) {
                checks += 1
                if checks == 2 { try external.write(to: fixture.file("wg0.conf")) }
            }
        }
        #expect(try Data(contentsOf: fixture.file("wg0.conf")) == external)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path) == ["wg0.conf"])
    }

    @Test func failedReplacementPreservesOriginalAndRemovesTemporaryFile() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let name = try InterfaceName("wg0")
        let original = try fixture.store().importConfiguration(fixture.source, name: name)
        let store = ConfigurationStore(rootDirectoryFD: fixture.fd, expectedOwner: getuid(), replaceFile: { _, _, _ in throw CocoaError(.fileWriteOutOfSpace) })
        #expect(throws: ConfigurationFailureCode.storageUnavailable) {
            try store.save(name, source: fixture.source + Data("\n# draft\n".utf8), expectedRevision: original.revision)
        }
        #expect(try Data(contentsOf: fixture.file("wg0.conf")) == fixture.source)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path) == ["wg0.conf"])
    }

    @Test func failedSaveDirectorySyncReportsUnconfirmedButFreshReadSeesNewBytes() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let name = try InterfaceName("wg0")
        let original = try fixture.store().importConfiguration(fixture.source, name: name)
        let updated = fixture.source + Data("\n# new\n".utf8)
        #expect(throws: ConfigurationFailureCode.unconfirmed) {
            try fixture.store(sync: { _ in false }).save(name, source: updated, expectedRevision: original.revision)
        }
        #expect(try fixture.store().readSource(name) == updated)
    }

    @Test func deleteRechecksRevisionAfterStopAndFailsClosedByDefault() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let name = try InterfaceName("wg0"), boot = UUID()
        let store = fixture.store()
        let original = try store.importConfiguration(fixture.source, name: name)
        let request = ConfigurationRequest(requestID: UUID(), deadline: try RequestDeadline.after(nanoseconds: 100, from: ContinuousInstant(bootSessionID: boot, continuousNanoseconds: 1)), operation: .delete(name, expectedRevision: original.revision))
        let data = try ConfigurationCodec.encodeRequest(request)
        let closed = ConfigurationService(store: store, bootSessionID: boot, now: { 1 })
        #expect(try ConfigurationCodec.decodeReply(closed.handle(data)).outcome == .failure(.unsupportedAction))
        let external = fixture.source + Data("\n# changed during stop\n".utf8)
        let service = ConfigurationService(store: store, bootSessionID: boot, now: { 1 }, deleteConfiguration: { stopped, body in
            #expect(stopped == name)
            #expect(FileManager.default.fileExists(atPath: fixture.file("wg0.conf").path))
            try external.write(to: fixture.file("wg0.conf"))
            try body()
        })
        #expect(try ConfigurationCodec.decodeReply(service.handle(data)).outcome == .failure(.configurationConflict))
        #expect(try store.readSource(name) == external)
    }

    @Test func stopFailurePreservesConfigurationAndSuccessfulDeleteRemovesMetadata() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let name = try InterfaceName("wg0"), boot = UUID()
        let store = fixture.store()
        let original = try store.importConfiguration(fixture.source, name: name)
        let request = ConfigurationRequest(requestID: UUID(), deadline: try RequestDeadline.after(nanoseconds: 100, from: ContinuousInstant(bootSessionID: boot, continuousNanoseconds: 1)), operation: .delete(name, expectedRevision: original.revision))
        let data = try ConfigurationCodec.encodeRequest(request)
        let service = ConfigurationService(store: store, bootSessionID: boot, now: { 1 }, deleteConfiguration: { _, _ in throw ConfigurationFailureCode.storageUnavailable })
        #expect(try ConfigurationCodec.decodeReply(service.handle(data)).outcome == .failure(.storageUnavailable))
        #expect(try store.readSource(name) == fixture.source)
        let successful = ConfigurationService(store: store, bootSessionID: boot, now: { 1 }, deleteConfiguration: { _, body in try body() })
        let reply = try successful.handle(data)
        #expect(try successful.handle(data) == reply)
        #expect(try ConfigurationCodec.decodeReply(reply).outcome == .deleted(name))
        #expect(try store.list().configurations.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("Library/Application Support/WirePin/records/wg0.json").path))
    }
}

extension ConfigurationManagementTests {
    @Test func invalidRowsCarryTheirFilenameWithoutExposingSource() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        _ = try fixture.store().importConfiguration(fixture.source, name: InterfaceName("good"))
        try Data("secret-invalid-source".utf8).write(to: fixture.file("invalid.conf"))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fixture.file("invalid.conf").path)
        let list = try fixture.store().list()
        #expect(list.configurations.count == 1)
        #expect(list.unavailableCount == 1)
        #expect(list.unavailableConfigurations.first?.fileName == "invalid.conf")
        #expect(list.unavailableConfigurations.first?.failure == .invalidConfiguration)
        #expect(!String(decoding: try JSONEncoder().encode(list), as: UTF8.self).contains("secret-invalid-source"))
    }

    @Test func staleDeleteDoesNotStopTheInterface() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let name = try InterfaceName("wg0"), boot = UUID()
        let original = try fixture.store().importConfiguration(fixture.source, name: name)
        try (fixture.source + Data("\n# external\n".utf8)).write(to: fixture.file("wg0.conf"))
        let service = ConfigurationService(store: fixture.store(), bootSessionID: boot, now: { 1 }, deleteConfiguration: { _, _ in
            Issue.record("A stale deletion must not stop the interface")
        })
        let request = ConfigurationRequest(requestID: UUID(), deadline: try RequestDeadline.after(nanoseconds: 100, from: ContinuousInstant(bootSessionID: boot, continuousNanoseconds: 1)), operation: .delete(name, expectedRevision: original.revision))
        #expect(try ConfigurationCodec.decodeReply(service.handle(ConfigurationCodec.encodeRequest(request))).outcome == .failure(.configurationConflict))
    }

    @Test func invalidDraftAndStaleRenameLeaveBothSourceAndNameUnchanged() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let name = try InterfaceName("wg0"), store = fixture.store()
        let original = try store.importConfiguration(fixture.source, name: name)
        #expect(throws: ConfigurationFailureCode.invalidConfiguration) {
            try store.save(name, source: Data("bad".utf8), expectedRevision: original.revision)
        }
        #expect(throws: ConfigurationFailureCode.configurationConflict) {
            try store.rename(name, displayName: ConfigurationDisplayName("changed"), expectedRevision: String(repeating: "f", count: 64))
        }
        #expect(try store.list().configurations == [original])
        #expect(try store.readSource(name) == fixture.source)
    }

    @Test func sourceAndURLRejectSymlinksAndUseTheInstallationNamespace() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let name = try InterfaceName("wg0")
        _ = try fixture.store().importConfiguration(fixture.source, name: name)
        let installation = try HelperInstallation(appIdentifier: "com.ixayda.WirePin.ConfigurationTests")
        let isolated = ConfigurationStore(installation: installation, rootDirectoryFD: fixture.fd, expectedOwner: getuid())
        #expect(throws: ConfigurationFailureCode.notFound) { try isolated.readSource(name) }
        #expect(throws: ConfigurationFailureCode.notFound) { try isolated.source(name) }
        try FileManager.default.removeItem(at: fixture.file("wg0.conf"))
        let outside = fixture.root.appendingPathComponent("outside")
        try fixture.source.write(to: outside)
        try FileManager.default.createSymbolicLink(at: fixture.file("wg0.conf"), withDestinationURL: outside)
        #expect(throws: ConfigurationFailureCode.storageUnavailable) { try fixture.store().readSource(name) }
        #expect(throws: ConfigurationFailureCode.storageUnavailable) { try fixture.store().source(name) }
        #expect(throws: ConfigurationFailureCode.storageUnavailable) { try fixture.store().configurationURL(name) }
    }
}

extension ConfigurationManagementTests {
    @Test(arguments: ["PreUp", "PostUp", "PreDown", "PostDown", "SaveConfig", "Table"])
    func saveRefusesUnsupportedHooksAndKeepsOriginal(field: String) throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let name = try InterfaceName("wg0"), store = fixture.store()
        let record = try store.importConfiguration(fixture.source, name: name)
        let source = Data(String(decoding: fixture.source, as: UTF8.self).replacingOccurrences(of: "[Interface]", with: "[Interface]\n\(field) = forbidden").utf8)
        #expect(throws: ConfigurationFailureCode.invalidConfiguration) {
            try store.save(name, source: source, expectedRevision: record.revision)
        }
        #expect(try store.readSource(name) == fixture.source)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path) == ["wg0.conf"])
    }
}

extension ConfigurationManagementTests {
    @Test func sourceSaveAndDetailsShareOneRevisionWithoutCallingStop() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let name = try InterfaceName("wg0"), boot = UUID()
        let original = try fixture.store().importConfiguration(fixture.source, name: name, displayName: ConfigurationDisplayName("Office"))
        let service = ConfigurationService(store: fixture.store(), bootSessionID: boot, now: { 1 }, deleteConfiguration: { _, _ in
            Issue.record("Reading and saving must never stop or reconnect a tunnel")
        })
        let deadline = try RequestDeadline.after(nanoseconds: 100, from: ContinuousInstant(bootSessionID: boot, continuousNanoseconds: 1))
        func send(_ operation: ConfigurationOperation) throws -> ConfigurationOutcome {
            let request = ConfigurationRequest(requestID: UUID(), deadline: deadline, operation: operation)
            return try ConfigurationCodec.decodeReply(service.handle(ConfigurationCodec.encodeRequest(request))).outcome
        }
        #expect(try send(.readSource(name)) == .source(ConfigurationSource(interfaceName: name, source: fixture.source)))
        let addresses = (1...12).map { "10.0.0.\($0)/32" }.joined(separator: ", ")
        let updated = Data(String(decoding: fixture.source, as: UTF8.self).replacingOccurrences(of: "10.0.0.2/24", with: addresses).utf8)
        let record = try StoredConfiguration(interfaceName: name, displayName: ConfigurationDisplayName("Office"), source: updated)
        let save = ConfigurationRequest(requestID: UUID(), deadline: deadline, operation: .save(name, source: updated, expectedRevision: original.revision))
        let data = try ConfigurationCodec.encodeRequest(save)
        let reply = try service.handle(data)
        #expect(try ConfigurationCodec.decodeReply(reply).outcome == .saved(record))
        #expect(try service.handle(data) == reply)
        guard case .details(let details) = try send(.details(name)) else { Issue.record("Missing public details"); return }
        #expect(details.addresses.count == 12)
        #expect(details.addresses.last == "10.0.0.12/32")
        #expect(details.configuration.addressPreview.count == 8)
        #expect(details.configuration == record)
        #expect(try fixture.store().readSource(name) == updated)
    }
}

extension ConfigurationManagementTests {
    @Test func deletionRemainsInsideStoppedInterfaceReservationThroughCommit() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let name = try InterfaceName("wg0"), boot = UUID()
        let store = fixture.store()
        let record = try store.importConfiguration(fixture.source, name: name)
        let service = ConfigurationService(store: store, bootSessionID: boot, now: { 1 }, deleteConfiguration: { reservedName, body in
            #expect(reservedName == name)
            #expect(FileManager.default.fileExists(atPath: fixture.file("wg0.conf").path))
            try body()
            // Releasing the reservation before the commit would leave this file present.
            #expect(!FileManager.default.fileExists(atPath: fixture.file("wg0.conf").path))
            #expect(try store.list().configurations.isEmpty)
        })
        let request = ConfigurationRequest(requestID: UUID(), deadline: try RequestDeadline.after(nanoseconds: 100, from: ContinuousInstant(bootSessionID: boot, continuousNanoseconds: 1)), operation: .delete(name, expectedRevision: record.revision))
        #expect(try ConfigurationCodec.decodeReply(service.handle(ConfigurationCodec.encodeRequest(request))).outcome == .deleted(name))
    }

    @Test func reservationFailureNeverDeletesAndMutationWithinReservationIsRechecked() throws {
        let fixture = try ConfigurationStoreFixture(); defer { fixture.clean() }
        let name = try InterfaceName("wg0"), boot = UUID()
        let store = fixture.store()
        let record = try store.importConfiguration(fixture.source, name: name)
        let request = ConfigurationRequest(requestID: UUID(), deadline: try RequestDeadline.after(nanoseconds: 100, from: ContinuousInstant(bootSessionID: boot, continuousNanoseconds: 1)), operation: .delete(name, expectedRevision: record.revision))
        let denied = ConfigurationService(store: store, bootSessionID: boot, now: { 1 }, deleteConfiguration: { _, _ in
            throw ConfigurationFailureCode.unsupportedAction
        })
        #expect(try ConfigurationCodec.decodeReply(denied.handle(ConfigurationCodec.encodeRequest(request))).outcome == .failure(.unsupportedAction))
        #expect(try store.readSource(name) == fixture.source)
        let changed = fixture.source + Data("\n# changed while reserved\n".utf8)
        let conflict = ConfigurationService(store: store, bootSessionID: boot, now: { 1 }, deleteConfiguration: { _, body in
            try changed.write(to: fixture.file("wg0.conf"))
            try body()
        })
        #expect(try ConfigurationCodec.decodeReply(conflict.handle(ConfigurationCodec.encodeRequest(request))).outcome == .failure(.configurationConflict))
        #expect(try store.readSource(name) == changed)
    }
}
