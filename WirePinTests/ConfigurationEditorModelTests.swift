import Foundation
import Synchronization
import Testing
import WirePinCore
@testable import WirePin

@MainActor
struct ConfigurationEditorModelTests {
    private let source = Data("[Interface]\nPrivateKey = dwdtCnMYpX08FsFyUbJmRd9ML4frwJkqsXf7pR25LCo=\n[Peer]\nPublicKey = AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=\n".utf8)

    @Test func onlyConfirmedSaveAllowsTheEditorToClose() async throws {
        let source = source, name = try InterfaceName("wg0")
        let model = ConfigurationEditorModel(configuration: try StoredConfiguration(interfaceName: name, source: source), readSource: { name in
            try ConfigurationSource(interfaceName: name, source: source)
        }, save: { name, data, _ in try StoredConfiguration(interfaceName: name, source: data) })
        await model.loadIfNeeded()
        model.draft += "\n# saved\n"
        #expect(await model.save())
        #expect(!model.isDirty)
    }

    @Test func busySaveKeepsTheDraftRetryableWithoutUncertainSubmission() async throws {
        let source = source, name = try InterfaceName("wg0")
        let model = ConfigurationEditorModel(configuration: try StoredConfiguration(interfaceName: name, source: source), readSource: { name in
            try ConfigurationSource(interfaceName: name, source: source)
        }, save: { _, _, _ in throw HelperClientError.busy })
        await model.loadIfNeeded()
        model.draft += "\n# edit\n"
        #expect(await model.save() == false)
        #expect(model.isDirty)
        #expect(model.canSave)
        #expect(!model.needsVerification)
        #expect(model.original?.source == source)
    }

    @Test func repeatedLoadingPreservesTheDraftWithoutAnotherRead() async throws {
        let name = try InterfaceName("wg0"), source = source, reads = Mutex(0)
        let model = ConfigurationEditorModel(configuration: try StoredConfiguration(interfaceName: name, source: source), readSource: { name in
            reads.withLock { $0 += 1 }
            return try ConfigurationSource(interfaceName: name, source: source)
        }, save: { _, _, _ in throw HelperClientError.transportFailure })

        await model.loadIfNeeded()
        #expect(!model.isDirty)
        model.draft += "\n# draft\n"
        await model.loadIfNeeded()
        #expect(reads.withLock { $0 } == 1)
        #expect(model.original?.source == source)
        #expect(model.draft.hasSuffix("# draft\n"))
        #expect(model.canSave)
    }

    @Test func failedInitialReadCanBeRetriedWithoutCreatingAnEmptyDraft() async throws {
        let name = try InterfaceName("wg0"), source = source, reads = Mutex(0)
        let model = ConfigurationEditorModel(configuration: try StoredConfiguration(interfaceName: name, source: source), readSource: { name in
            if reads.withLock({ $0 += 1; return $0 }) == 1 { throw HelperClientError.transportFailure }
            return try ConfigurationSource(interfaceName: name, source: source)
        }, save: { _, _, _ in throw HelperClientError.transportFailure })

        await model.loadIfNeeded()
        #expect(model.original == nil)
        #expect(model.feedback != nil)
        #expect(!model.canSave)
        #expect(!model.isBusy)
        await model.reloadDiscardingChanges()
        #expect(reads.withLock { $0 } == 2)
        #expect(model.original?.source == source)
        #expect(Data(model.draft.utf8) == source)
        #expect(model.feedback == nil)
        #expect(!model.isDirty)
    }

    @Test(arguments: [HelperClientError.transportFailure, .invalidReply, .busy])
    func readFailureUsesEditorCopy(error: HelperClientError) async throws {
        let model = ConfigurationEditorModel(configuration: try StoredConfiguration(interfaceName: InterfaceName("wg0"), source: source),
            readSource: { _ in throw error }, save: { _, _, _ in throw HelperClientError.transportFailure })
        await model.loadIfNeeded()
        #expect(model.message == "无法读取配置，请检查助手状态后重新载入。")
        #expect(model.feedback?.tone == StatusTone.operationFailure(error))
    }

    @Test func lostSaveReplyVerifiesFreshSourceWithoutResending() async throws {
        let name = try InterfaceName("wg0"), source = source
        let disk = Mutex(source), writes = Mutex(0)
        let model = ConfigurationEditorModel(configuration: try StoredConfiguration(interfaceName: name, source: source), readSource: { name in
            try ConfigurationSource(interfaceName: name, source: disk.withLock { $0 })
        }, save: { name, submitted, expected in
            #expect(expected == ConfigurationRevision.digest(source))
            writes.withLock { $0 += 1 }; disk.withLock { $0 = submitted }
            throw HelperClientError.connectionInterrupted
        })
        await model.loadIfNeeded()
        let draft = String(decoding: source, as: UTF8.self) + "\n# draft\n"
        model.draft = draft
        await model.save()
        #expect(model.needsVerification)
        #expect(model.isDirty)
        #expect(model.draft == draft)
        await model.save()
        #expect(writes.withLock { $0 } == 1)
        await model.verifySave()
        #expect(!model.needsVerification)
        #expect(!model.isDirty)
        #expect(model.draft == draft)
        #expect(writes.withLock { $0 } == 1)
    }

    @Test func conflictAndFailedReloadPreserveDraftAndOriginal() async throws {
        let name = try InterfaceName("wg0"), source = source
        let readable = Mutex(true)
        let model = ConfigurationEditorModel(configuration: try StoredConfiguration(interfaceName: name, source: source), readSource: { name in
            guard readable.withLock({ $0 }) else { throw HelperClientError.transportFailure }
            return try ConfigurationSource(interfaceName: name, source: source)
        }, save: { _, _, _ in throw ConfigurationClientError.rejected(.configurationConflict) })
        await model.loadIfNeeded()
        model.draft += "\n# draft\n"
        let draft = model.draft
        await model.save()
        #expect(model.conflicted)
        #expect(model.draft == draft)
        #expect(model.original?.source == source)
        readable.withLock { $0 = false }
        await model.reloadDiscardingChanges()
        #expect(model.draft == draft)
        #expect(model.original?.source == source)
        #expect(model.isDirty)
    }

    @Test func verificationDistinguishesUnchangedAndConflictingDisk() async throws {
        for changed in [false, true] {
            let name = try InterfaceName("wg0"), source = source
            let disk = Mutex(source)
            let model = ConfigurationEditorModel(configuration: try StoredConfiguration(interfaceName: name, source: source), readSource: { name in
                try ConfigurationSource(interfaceName: name, source: disk.withLock { $0 })
            }, save: { _, _, _ in throw HelperClientError.timedOut })
            await model.loadIfNeeded()
            model.draft += "\n# draft\n"
            await model.save()
            if changed { disk.withLock { $0 += Data("\n# external\n".utf8) } }
            await model.verifySave()
            #expect(model.conflicted == changed)
            #expect(!model.needsVerification)
            #expect(model.isDirty)
        }
    }

    @Test func guardRequiresExplicitDiscardAndBlocksWhileBusy() {
        var dirty = true, busy = false, confirmations = 0
        let guardModel = ConfigurationDraftGuard(confirmDiscard: { confirmations += 1; return false })
        let token = guardModel.register { busy ? .busy : dirty ? .dirty : .ready }
        #expect(!guardModel.canExit())
        #expect(confirmations == 1)
        busy = true
        #expect(!guardModel.canExit())
        #expect(confirmations == 1)
        busy = false; dirty = false
        #expect(guardModel.canExit())
        guardModel.unregister(token)
    }
}

extension ConfigurationEditorModelTests {
    @Test(arguments: ["PreUp", "PostUp", "PreDown", "PostDown", "SaveConfig", "Table"])
    func unsupportedHooksAndOptionsNeverReachSave(field: String) async throws {
        let name = try InterfaceName("wg0"), source = source
        let model = ConfigurationEditorModel(configuration: try StoredConfiguration(interfaceName: name, source: source), readSource: { name in
            try ConfigurationSource(interfaceName: name, source: source)
        }, save: { _, _, _ in
            Issue.record("Unsupported configuration reached helper save")
            throw HelperClientError.transportFailure
        })
        await model.loadIfNeeded()
        model.draft = String(decoding: source, as: UTF8.self).replacingOccurrences(of: "[Interface]", with: "[Interface]\n\(field) = forbidden")
        let draft = model.draft
        await model.save()
        #expect(model.draft == draft)
        #expect(model.isDirty)
        #expect(!model.needsVerification)
        #expect(model.message != nil)
    }

    @Test func failedVerificationKeepsDraftAndRequiresAnotherRead() async throws {
        let name = try InterfaceName("wg0"), source = source
        let readable = Mutex(true)
        let model = ConfigurationEditorModel(configuration: try StoredConfiguration(interfaceName: name, source: source), readSource: { name in
            guard readable.withLock({ $0 }) else { throw HelperClientError.transportFailure }
            return try ConfigurationSource(interfaceName: name, source: source)
        }, save: { _, _, _ in throw HelperClientError.timedOut })
        await model.loadIfNeeded()
        model.draft += "\n# retained\n"
        await model.save()
        readable.withLock { $0 = false }
        await model.verifySave()
        #expect(model.needsVerification)
        #expect(!model.canSave)
        #expect(model.isDirty)
        #expect(model.draft.hasSuffix("# retained\n"))
        readable.withLock { $0 = true }
        await model.verifySave()
        #expect(!model.needsVerification)
        #expect(model.canSave)
    }
}

extension ConfigurationEditorModelTests {
    @Test func openingSourceWithBOMAndMixedNewlinesDoesNotCreateADraftChange() async throws {
        let name = try InterfaceName("wg0")
        let original = Data([0xef, 0xbb, 0xbf]) + Data(String(decoding: source, as: UTF8.self).replacingOccurrences(of: "[Interface]\n", with: "[Interface]\r\n").utf8)
        let model = ConfigurationEditorModel(configuration: try StoredConfiguration(interfaceName: name, source: original), readSource: { name in
            try ConfigurationSource(interfaceName: name, source: original)
        }, save: { _, _, _ in throw HelperClientError.transportFailure })
        await model.loadIfNeeded()
        #expect(!model.isDirty)
        #expect(Data(model.draft.utf8) == original)
    }
}
