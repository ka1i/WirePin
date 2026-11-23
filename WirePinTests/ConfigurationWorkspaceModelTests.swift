import Foundation
import Synchronization
import Testing
import WirePinCore
@testable import WirePin

@MainActor
struct ConfigurationWorkspaceModelTests {
    private let source = Data("[Interface]\nPrivateKey = dwdtCnMYpX08FsFyUbJmRd9ML4frwJkqsXf7pR25LCo=\n[Peer]\nPublicKey = AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=\n".utf8)

    @Test(arguments: ["wg0", "办公室"])
    func displayNameConflictEndsImportWithoutAnInterfaceNameRetry(suggestedName: String) async throws {
        let failure = ConfigurationFailureCode.displayNameConflict
        let source = source, sends = Mutex(0)
        let existing = try StoredConfiguration(interfaceName: InterfaceName("existing"), displayName: ConfigurationDisplayName(suggestedName), source: source)
        let model = ConfigurationWorkspaceModel(readFile: { _ in ConfigurationImportFile(source: source, suggestedName: suggestedName) }, list: {
            ConfigurationList(configurations: [existing])
        }, importConfiguration: { _, _, _ in
            sends.withLock { $0 += 1 }
            throw ConfigurationClientError.rejected(failure)
        })
        await model.refresh()
        await model.importFile(URL(fileURLWithPath: "/fixture.conf"))
        if model.needsName { await model.confirmName("wg2") }
        guard case .failed = model.importState else { Issue.record("A display-name conflict must end the import"); return }
        #expect(model.importMessage?.contains("显示名称") == true)
        #expect(model.importMessage?.contains("重新导入") == true)
        #expect(model.canChooseFile)
        #expect(!model.needsName)
        #expect(model.lastImportedName == nil)
        #expect(model.configurations == [existing])
        model.dismissNamePrompt()
        await model.confirmName("wg3")
        #expect(sends.withLock { $0 } == 1)
        guard case .failed = model.importState else { Issue.record("Dismissing the old name sheet erased the failure"); return }
    }

    @Test func duplicateDisplayNameOnRenameKeepsTheExistingNameAndExplainsTheConflict() async throws {
        let failure = ConfigurationFailureCode.displayNameConflict
        let record = try StoredConfiguration(interfaceName: InterfaceName("wg0"), displayName: ConfigurationDisplayName("Home"), source: source)
        let model = ConfigurationWorkspaceModel(readFile: { _ in throw CocoaError(.fileReadUnknown) }, list: {
            ConfigurationList(configurations: [record])
        }, importConfiguration: { _, _, _ in throw CocoaError(.fileWriteUnknown) }, rename: { _, _, _ in
            throw ConfigurationClientError.rejected(failure)
        })
        await model.refresh()
        #expect(await model.rename(record, to: "Office") == false)
        #expect(model.configurations == [record])
        #expect(model.actionErrors[record.id]?.contains("显示名称") == true)
        #expect(model.canPerformActions)
    }

    @Test func reconciliationDoesNotConfirmALostDisplayName() async throws {
        let source = source
        let record = try StoredConfiguration(interfaceName: InterfaceName("wg0"), source: source)
        let model = ConfigurationWorkspaceModel(readFile: { _ in ConfigurationImportFile(source: source, suggestedName: "办公室") }, list: {
            ConfigurationList(configurations: [record])
        }, importConfiguration: { _, _, _ in throw HelperClientError.timedOut })
        await model.importFile(URL(fileURLWithPath: "/fixture.conf"))
        await model.confirmName("wg0")
        #expect(model.importState == .unconfirmed)
        #expect(model.lastImportedName == nil)
    }

    @Test func aSimilarDirectoryNameStillImportsTheSelectedFile() async throws {
        let source = source
        let record = try StoredConfiguration(interfaceName: InterfaceName("wg0"), source: source)
        let model = ConfigurationWorkspaceModel(readFile: { _ in ConfigurationImportFile(source: source, suggestedName: "wg0") }, list: {
            ConfigurationList(configurations: [record])
        }, importConfiguration: { _, _, _ in record })
        await model.importFile(URL(fileURLWithPath: "/etc/wireguard-backup/wg0.conf"))
        #expect(model.importState == .imported(record.interfaceName))
    }

    @Test(arguments: ["/etc/wireguard/existing.conf", "/private/etc/wireguard/existing.conf"])
    func selectingAnExistingSystemConfigurationRefreshesWithoutReadingOrImporting(path: String) async throws {
        let record = try StoredConfiguration(interfaceName: InterfaceName("existing"), source: source)
        let model = ConfigurationWorkspaceModel(readFile: { _ in
            Issue.record("The app must not read a system configuration"); throw CocoaError(.fileReadNoPermission)
        }, list: { ConfigurationList(configurations: [record]) }, importConfiguration: { _, _, _ in
            Issue.record("An existing system configuration must not be reimported"); throw CocoaError(.fileWriteUnknown)
        })
        await model.importFile(URL(fileURLWithPath: path))
        #expect(model.configurations == [record])
        #expect(model.listState == .loaded)
        #expect(!model.needsName)
    }

    @Test func fileSelectionFailureIsNotReportedAsCancellation() {
        let model = ConfigurationWorkspaceModel(readFile: { _ in throw CocoaError(.fileReadUnknown) }, list: { ConfigurationList(configurations: []) }, importConfiguration: { _, _, _ in throw CocoaError(.fileWriteUnknown) })
        model.fileSelectionFailed(CocoaError(.fileReadNoPermission))
        guard case .failed = model.importState else { Issue.record("Read failure was reported as cancellation"); return }
        model.fileSelectionFailed(CocoaError(.userCancelled))
        #expect(model.importState == .cancelled)
    }

    @Test func successfulImportReloadsTheWorkspaceWithoutConnecting() async throws {
        let source = source
        let record = try StoredConfiguration(interfaceName: InterfaceName("wg0"), source: source)
        let sends = Mutex(0)
        let model = ConfigurationWorkspaceModel(readFile: { _ in ConfigurationImportFile(source: source, suggestedName: "wg0") }, list: { ConfigurationList(configurations: [record]) }, importConfiguration: { _, _, _ in sends.withLock { $0 += 1 }; return record })
        await model.importFile(URL(fileURLWithPath: "/fixture.conf"))
        #expect(model.configurations == [record])
        #expect(model.importState == .imported(record.interfaceName))
        #expect(model.lastImportedName == record.interfaceName.value)
        model.dismissNamePrompt()
        #expect(model.importState == .imported(record.interfaceName))
        #expect(sends.withLock { $0 } == 1)
    }

    @Test func invalidNameWaitsForUserAndCancellationWritesNothing() async {
        let source = source
        let sends = Mutex(0)
        let model = ConfigurationWorkspaceModel(readFile: { _ in ConfigurationImportFile(source: source, suggestedName: "办公室") }, list: { ConfigurationList(configurations: []) }, importConfiguration: { _, _, _ in sends.withLock { $0 += 1 }; throw ConfigurationClientError.rejected(.invalidRequest) })
        await model.importFile(URL(fileURLWithPath: "/fixture.conf"))
        #expect(model.needsName)
        await model.confirmName("../bad")
        #expect(model.needsName)
        model.cancelImport()
        #expect(!model.needsName)
        #expect(sends.withLock { $0 } == 0)
    }

    @Test func invalidConfigurationNeverReachesTheHelper() async {
        let source = Data("[Interface]\nPrivateKey = invalid-private-key\n".utf8)
        let sends = Mutex(0)
        let model = ConfigurationWorkspaceModel(readFile: { _ in ConfigurationImportFile(source: source, suggestedName: "wg0") }, list: { ConfigurationList(configurations: []) }, importConfiguration: { _, _, _ in sends.withLock { $0 += 1 }; throw ConfigurationClientError.rejected(.invalidRequest) })
        await model.importFile(URL(fileURLWithPath: "/fixture.conf"))
        guard case .failed = model.importState else { Issue.record("Invalid source was accepted"); return }
        #expect(sends.withLock { $0 } == 0)
        #expect(!model.needsName)
        #expect(model.lastImportedName == nil)
        #expect(model.importMessage?.contains("invalid-private-key") == false)
    }

    @Test func conflictOffersAnotherNameWithoutOverwritingOrAutomaticRetry() async {
        let source = source
        let sends = Mutex(0)
        let model = ConfigurationWorkspaceModel(readFile: { _ in ConfigurationImportFile(source: source, suggestedName: "wg0") }, list: { ConfigurationList(configurations: []) }, importConfiguration: { _, _, _ in sends.withLock { $0 += 1 }; throw ConfigurationClientError.rejected(.nameConflict) })
        await model.importFile(URL(fileURLWithPath: "/fixture.conf"))
        #expect(model.needsName)
        #expect(sends.withLock { $0 } == 1)
    }

    @Test func renamingAfterConflictImportsTheOriginalSourceAndSelectsTheNewInterface() async throws {
        let source = source
        let record = try StoredConfiguration(interfaceName: InterfaceName("wg1"), displayName: ConfigurationDisplayName("办公室"), source: source)
        let names = Mutex<[String]>([])
        let model = ConfigurationWorkspaceModel(readFile: { _ in ConfigurationImportFile(source: source, suggestedName: "办公室") }, list: { ConfigurationList(configurations: [record]) }, importConfiguration: { data, name, displayName in
            #expect(data == source)
            #expect(displayName.value == "办公室")
            names.withLock { $0.append(name.value) }
            if name.value == "wg0" { throw ConfigurationClientError.rejected(.nameConflict) }
            return record
        })
        await model.importFile(URL(fileURLWithPath: "/fixture.conf"))
        await model.confirmName("../bad")
        #expect(model.needsName)
        #expect(names.withLock { $0.isEmpty })
        await model.confirmName("wg0")
        #expect(model.needsName)
        #expect(model.lastImportedName == nil)
        await model.confirmName("wg1")
        model.dismissNamePrompt()
        #expect(model.importState == .imported(record.interfaceName))
        #expect(model.configurations == [record])
        #expect(model.lastImportedName == "wg1")
        #expect(names.withLock { $0 } == ["wg0", "wg1"])
    }

    @Test func lostReplyReconcilesByNameAndContentWithoutResending() async throws {
        let source = source
        let record = try StoredConfiguration(interfaceName: InterfaceName("wg0"), source: source)
        let sends = Mutex(0)
        let model = ConfigurationWorkspaceModel(readFile: { _ in ConfigurationImportFile(source: source, suggestedName: "wg0") }, list: { ConfigurationList(configurations: [record]) }, importConfiguration: { _, _, _ in sends.withLock { $0 += 1 }; throw HelperClientError.timedOut })
        await model.importFile(URL(fileURLWithPath: "/fixture.conf"))
        #expect(model.importState == .imported(record.interfaceName))
        #expect(sends.withLock { $0 } == 1)
    }

    @Test func failedReconciliationDoesNotClaimSuccessOrAbsence() async {
        let source = source
        let model = ConfigurationWorkspaceModel(readFile: { _ in ConfigurationImportFile(source: source, suggestedName: "wg0") }, list: { throw HelperClientError.connectionInvalidated }, importConfiguration: { _, _, _ in throw HelperClientError.timedOut })
        await model.importFile(URL(fileURLWithPath: "/fixture.conf"))
        #expect(model.importState == .unconfirmed)
        #expect(model.lastImportedName == nil)
    }

    @Test(arguments: [false, true])
    func successfulQueryWithoutMatchingContentDoesNotConfirmTheImport(existingName: Bool) async throws {
        let source = source
        let differentSource = source + Data("# another revision\n".utf8)
        let record = try StoredConfiguration(interfaceName: InterfaceName("wg0"), source: differentSource)
        let sends = Mutex(0)
        let model = ConfigurationWorkspaceModel(readFile: { _ in ConfigurationImportFile(source: source, suggestedName: "wg0") }, list: { ConfigurationList(configurations: existingName ? [record] : []) }, importConfiguration: { _, _, _ in sends.withLock { $0 += 1 }; throw HelperClientError.timedOut })
        await model.importFile(URL(fileURLWithPath: "/fixture.conf"))
        #expect(model.listState == .loaded)
        #expect(model.importState == .unconfirmed)
        #expect(model.lastImportedName == nil)
        #expect(sends.withLock { $0 } == 1)
    }

    @Test(arguments: [false, true])
    func manualRefreshConfirmsAnImportAfterTheFirstQueryFailed(lostReply: Bool) async throws {
        let source = source
        let record = try StoredConfiguration(interfaceName: InterfaceName("wg0"), source: source)
        let queries = Mutex(0)
        let sends = Mutex(0)
        let model = ConfigurationWorkspaceModel(readFile: { _ in ConfigurationImportFile(source: source, suggestedName: "wg0") }, list: {
            let call = queries.withLock { $0 += 1; return $0 }
            if call == 1 { throw HelperClientError.connectionInvalidated }
            return ConfigurationList(configurations: [record])
        }, importConfiguration: { _, _, _ in
            sends.withLock { $0 += 1 }
            if lostReply { throw HelperClientError.timedOut }
            return record
        })
        await model.importFile(URL(fileURLWithPath: "/fixture.conf"))
        #expect(model.importState == (lostReply ? .unconfirmed : .saved(record.interfaceName)))
        await model.refresh()
        #expect(model.importState == .imported(record.interfaceName))
        #expect(model.lastImportedName == "wg0")
        #expect(sends.withLock { $0 } == 1)
    }

    @Test func laterRefreshStillRequiresMatchingContent() async throws {
        let source = source
        let different = try StoredConfiguration(interfaceName: InterfaceName("wg0"), source: source + Data("# different\n".utf8))
        let model = ConfigurationWorkspaceModel(readFile: { _ in ConfigurationImportFile(source: source, suggestedName: "wg0") }, list: {
            ConfigurationList(configurations: [different])
        }, importConfiguration: { _, _, _ in throw HelperClientError.timedOut })
        await model.importFile(URL(fileURLWithPath: "/fixture.conf"))
        await model.refresh()
        #expect(model.importState == .unconfirmed)
        #expect(model.lastImportedName == nil)
    }

    @Test func aNewImportDiscardsThePreviousUnconfirmedResult() async throws {
        let source = source
        let previous = try StoredConfiguration(interfaceName: InterfaceName("wg0"), source: source)
        let queries = Mutex(0)
        let model = ConfigurationWorkspaceModel(readFile: { url in
            ConfigurationImportFile(source: url.lastPathComponent == "valid.conf" ? source : Data("invalid".utf8), suggestedName: "wg0")
        }, list: {
            let call = queries.withLock { $0 += 1; return $0 }
            return ConfigurationList(configurations: call == 1 ? [] : [previous])
        }, importConfiguration: { _, _, _ in throw HelperClientError.timedOut })
        await model.importFile(URL(fileURLWithPath: "/valid.conf"))
        #expect(model.importState == .unconfirmed)
        await model.importFile(URL(fileURLWithPath: "/invalid.conf"))
        await model.refresh()
        guard case .failed = model.importState else { Issue.record("A previous import replaced the latest result"); return }
        #expect(model.lastImportedName == nil)
    }
}

extension ConfigurationWorkspaceModelTests {
    @Test func repairedEditorMovesInvalidRowIntoTheValidList() async throws {
        let name = try InterfaceName("wg0"), malformed = Data("broken".utf8), repaired = source
        let reference = try ConfigurationReference(interfaceName: name, displayName: ConfigurationDisplayName("Office"), revision: ConfigurationRevision.digest(malformed))
        let unavailable = try UnavailableConfiguration(fileName: "wg0.conf", failure: .invalidConfiguration, repairReference: reference)
        let model = ConfigurationWorkspaceModel(readFile: { _ in throw CocoaError(.fileReadUnknown) }, list: {
            ConfigurationList(configurations: [], unavailableConfigurations: [unavailable])
        }, importConfiguration: { _, _, _ in throw CocoaError(.fileWriteUnknown) }, readSource: { requested in
            #expect(requested == name)
            return try ConfigurationSource(interfaceName: name, source: malformed)
        }, save: { requested, data, revision in
            #expect(requested == name)
            #expect(revision == reference.revision)
            #expect(data == repaired)
            return try StoredConfiguration(interfaceName: name, displayName: reference.displayName, source: data)
        })
        await model.refresh()
        let editor = model.makeEditor(for: reference)
        await editor.loadIfNeeded()
        #expect(editor.draft == "broken")
        editor.draft = String(decoding: repaired, as: UTF8.self)
        await editor.save()
        #expect(!editor.isDirty)
        #expect(model.unavailableConfigurations.isEmpty)
        #expect(model.configurations.first?.displayName.value == "Office")
        #expect(model.configurations.first?.revision == ConfigurationRevision.digest(repaired))
    }

    @Test(arguments: [false, true])
    func invalidRowDeletionRequiresAConfirmedReply(fails: Bool) async throws {
        let reference = try ConfigurationReference(interfaceName: InterfaceName("wg0"), revision: ConfigurationRevision.digest(Data("broken".utf8)))
        let row = try UnavailableConfiguration(fileName: "wg0.conf", failure: .invalidConfiguration, repairReference: reference)
        let model = ConfigurationWorkspaceModel(readFile: { _ in throw CocoaError(.fileReadUnknown) }, list: {
            ConfigurationList(configurations: [], unavailableConfigurations: [row])
        }, importConfiguration: { _, _, _ in throw CocoaError(.fileWriteUnknown) }, delete: { name, revision in
            #expect(name == reference.interfaceName)
            #expect(revision == reference.revision)
            if fails { throw ConfigurationClientError.rejected(.configurationConflict) }
        })
        await model.refresh()
        #expect(await model.delete(reference) == !fails)
        #expect(model.unavailableConfigurations == (fails ? [row] : []))
        #expect((model.actionErrors[reference.id] != nil) == fails)
    }

    @Test func busyListResponsePreservesPreviousSnapshotAndAvailability() async throws {
        let record = try StoredConfiguration(interfaceName: InterfaceName("wg0"), source: source)
        let queries = Mutex(0)
        let model = ConfigurationWorkspaceModel(readFile: { _ in throw CocoaError(.fileReadUnknown) }, list: {
            if queries.withLock({ $0 += 1; return $0 }) == 2 { throw HelperClientError.busy }
            return ConfigurationList(configurations: [record])
        }, importConfiguration: { _, _, _ in throw CocoaError(.fileWriteUnknown) })
        await model.refresh()
        await model.refresh()
        #expect(model.listState == .loaded)
        #expect(model.listError == nil)
        #expect(model.configurations == [record])
    }

    @Test func refreshDuringEditorSaveKeepsTheLoadedListAvailable() async throws {
        let record = try StoredConfiguration(interfaceName: InterfaceName("wg0"), source: source)
        let source = source, gate = ConfigurationMutationGate()
        let model = ConfigurationWorkspaceModel(readFile: { _ in throw CocoaError(.fileReadUnknown) }, list: {
            if await gate.isWaiting { throw HelperClientError.busy }
            return ConfigurationList(configurations: [record])
        }, importConfiguration: { _, _, _ in throw CocoaError(.fileWriteUnknown) }, readSource: { name in
            try ConfigurationSource(interfaceName: name, source: source)
        }, save: { name, data, _ in
            await gate.suspend()
            return try StoredConfiguration(interfaceName: name, source: data)
        })
        await model.refresh()
        let editor = model.makeEditor(for: record)
        await editor.loadIfNeeded()
        editor.draft += "\n# edit\n"
        let save = Task { await editor.save() }
        await gate.waitUntilSuspended()
        await model.refresh()
        #expect(model.listState == .loaded)
        #expect(model.listError == nil)
        await gate.resume()
        await save.value
        #expect(model.configurations.first?.revision == ConfigurationRevision.digest(Data(editor.draft.utf8)))
    }

    @Test func refreshDuringDeleteKeepsTheLoadedListAvailable() async throws {
        let record = try StoredConfiguration(interfaceName: InterfaceName("wg0"), source: source)
        let gate = ConfigurationMutationGate()
        let model = ConfigurationWorkspaceModel(readFile: { _ in throw CocoaError(.fileReadUnknown) }, list: {
            if await gate.isWaiting { throw HelperClientError.busy }
            return ConfigurationList(configurations: [record])
        }, importConfiguration: { _, _, _ in throw CocoaError(.fileWriteUnknown) }, delete: { _, _ in await gate.suspend() })
        await model.refresh()
        let deletion = Task { await model.delete(record) }
        await gate.waitUntilSuspended()
        await model.refresh()
        #expect(model.listState == .loaded)
        #expect(model.listError == nil)
        #expect(model.configurations == [record])
        await gate.resume()
        #expect(await deletion.value)
        #expect(model.configurations.isEmpty)
    }

    @Test func renameUpdatesOnlyTheDisplayNameAndFailedDeleteRetainsTheRow() async throws {
        let name = try InterfaceName("wg0"), source = source
        let record = try StoredConfiguration(interfaceName: name, source: source)
        let renamed = try StoredConfiguration(interfaceName: name, displayName: ConfigurationDisplayName("Office"), source: source)
        let model = ConfigurationWorkspaceModel(readFile: { _ in throw CocoaError(.fileReadUnknown) }, list: {
            ConfigurationList(configurations: [record])
        }, importConfiguration: { _, _, _ in throw CocoaError(.fileWriteUnknown) }, rename: { requested, displayName, expected in
            #expect(requested == name)
            #expect(displayName.value == "Office")
            #expect(expected == record.revision)
            return renamed
        }, delete: { requested, expected in
            #expect(requested == name)
            #expect(expected == record.revision)
            throw HelperClientError.connectionInterrupted
        })
        await model.refresh()
        #expect(await model.rename(record, to: "Office"))
        #expect(model.configurations == [renamed])
        #expect(!(await model.delete(renamed)))
        #expect(model.configurations == [renamed])
        #expect(model.actionErrors[record.id] != nil)
        #expect(!model.isPerformingAction)
    }

    @Test func confirmedDeleteRemovesTheRow() async throws {
        let record = try StoredConfiguration(interfaceName: InterfaceName("wg0"), source: source)
        let model = ConfigurationWorkspaceModel(readFile: { _ in throw CocoaError(.fileReadUnknown) }, list: {
            ConfigurationList(configurations: [record])
        }, importConfiguration: { _, _, _ in throw CocoaError(.fileWriteUnknown) }, delete: { _, _ in })
        await model.refresh()
        #expect(await model.delete(record))
        #expect(model.configurations.isEmpty)
    }
}

private actor ConfigurationMutationGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var observers: [CheckedContinuation<Void, Never>] = []
    var isWaiting: Bool { continuation != nil }
    func suspend() async {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            observers.forEach { $0.resume() }; observers.removeAll()
        }
    }
    func waitUntilSuspended() async {
        if continuation != nil { return }
        await withCheckedContinuation { observers.append($0) }
    }
    func resume() { continuation?.resume(); continuation = nil }
}
