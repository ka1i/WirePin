import Foundation
import Observation
import WirePinCore

@MainActor @Observable
final class ConfigurationEditorModel {
    let configuration: ConfigurationReference
    var draft = ""
    private(set) var original: ConfigurationSource?
    private(set) var isBusy = false
    private(set) var conflicted = false
    private(set) var feedback: StatusMessage?
    var message: String? { feedback?.text }
    @ObservationIgnored private var submitted: Data?
    @ObservationIgnored private let readSource: @Sendable (InterfaceName) async throws -> ConfigurationSource
    @ObservationIgnored private let saveSource: @Sendable (InterfaceName, Data, String) async throws -> StoredConfiguration
    @ObservationIgnored private let didSave: @MainActor (StoredConfiguration) -> Void

    convenience init(configuration: StoredConfiguration,
         readSource: @escaping @Sendable (InterfaceName) async throws -> ConfigurationSource,
         save: @escaping @Sendable (InterfaceName, Data, String) async throws -> StoredConfiguration,
         didSave: @escaping @MainActor (StoredConfiguration) -> Void = { _ in }) {
        self.init(configuration: configuration.reference, readSource: readSource, save: save, didSave: didSave)
    }

    init(configuration: ConfigurationReference,
         readSource: @escaping @Sendable (InterfaceName) async throws -> ConfigurationSource,
         save: @escaping @Sendable (InterfaceName, Data, String) async throws -> StoredConfiguration,
         didSave: @escaping @MainActor (StoredConfiguration) -> Void = { _ in }) {
        self.configuration = configuration
        self.readSource = readSource
        saveSource = save
        self.didSave = didSave
    }

    var isDirty: Bool { original.map { Data(draft.utf8) != $0.source } ?? false }
    var needsVerification: Bool { submitted != nil }
    var canSave: Bool { isDirty && !isBusy && !conflicted && !needsVerification }
    var exitState: ConfigurationDraftGuard.ExitState { isBusy ? .busy : isDirty || needsVerification ? .dirty : .ready }

    func loadIfNeeded() async {
        if original == nil { await reloadDiscardingChanges() }
    }

    /// Call only after the user confirms discarding a dirty or unverified draft.
    /// A failed read leaves the original, draft and submission intact.
    func reloadDiscardingChanges() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let fresh = try await readSource(configuration.interfaceName)
            guard fresh.interfaceName == configuration.interfaceName else { throw HelperClientError.invalidReply }
            original = fresh
            // ConfigurationSource already validates UTF-8. Decoding preserves a leading BOM,
            // unlike String(data:encoding:), so loading untouched source does not dirty it.
            draft = String(decoding: fresh.source, as: UTF8.self)
            submitted = nil
            conflicted = false
            feedback = nil
        } catch {
            let failure = ConfigurationWorkspaceModel.feedback(for: error)
            if let transportError = error as? HelperClientError,
               transportError != .peerRejected, transportError != .timedOut {
                feedback = StatusMessage("无法读取配置，请检查助手状态后重新载入。", tone: failure.tone)
            } else {
                feedback = failure
            }
        }
    }

    @discardableResult
    func save() async -> Bool {
        guard canSave, let original else { return false }
        let source = Data(draft.utf8)
        do { _ = try ConfigurationParser.parse(source) }
        catch { feedback = ConfigurationWorkspaceModel.feedback(for: error); return false }
        isBusy = true
        defer { isBusy = false }
        do {
            let record = try await saveSource(configuration.interfaceName, source, original.revision)
            guard record.interfaceName == configuration.interfaceName,
                  record.revision == ConfigurationRevision.digest(source) else { throw HelperClientError.invalidReply }
            self.original = try ConfigurationSource(interfaceName: configuration.interfaceName, source: source)
            feedback = StatusMessage("配置已保存。正在运行的接口继续使用原配置；下次手动连接时生效。", tone: .success)
            didSave(record)
            return true
        } catch HelperClientError.busy {
            feedback = StatusMessage("助手正在处理其他请求，请稍后重试保存。", tone: .warning)
        } catch ConfigurationClientError.rejected(.configurationConflict) {
            conflicted = true
            feedback = StatusMessage("磁盘配置已发生变化。草稿已保留，请核对后重新载入。", tone: .warning)
        } catch let error as ConfigurationClientError where error != .rejected(.unconfirmed) {
            feedback = ConfigurationWorkspaceModel.feedback(for: error)
        } catch {
            submitted = source
            feedback = StatusMessage("保存结果尚未确认。草稿已保留，请核实磁盘内容；不会自动重发。", tone: .warning)
        }
        return false
    }

    /// A distinct read request; this never resends the save, even if disk is unchanged.
    func verifySave() async {
        guard let submitted, let original, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let disk = try await readSource(configuration.interfaceName)
            guard disk.interfaceName == configuration.interfaceName else { throw HelperClientError.invalidReply }
            self.submitted = nil
            if disk.source == submitted {
                self.original = disk
                feedback = StatusMessage("已核实保存结果，磁盘内容与提交的草稿一致。", tone: .success)
                didSave(try StoredConfiguration(interfaceName: configuration.interfaceName, displayName: configuration.displayName, source: disk.source))
            } else if disk.source == original.source {
                feedback = StatusMessage("磁盘仍是原版本。草稿已保留，可以手动重试保存。", tone: .warning)
            } else {
                conflicted = true
                feedback = StatusMessage("磁盘已有其他修改。草稿已保留，请核对后重新载入。", tone: .warning)
            }
        } catch {
            feedback = StatusMessage("仍无法核实保存结果。草稿已保留，请稍后再次核实。", tone: .warning)
        }
    }
}
