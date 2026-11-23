import Foundation
import Observation
import WirePinCore

@MainActor @Observable
final class ConfigurationWorkspaceModel {
    enum ListState { case idle, loading, loaded, unavailable }
    enum ImportState: Equatable {
        case idle, reading, importing, reconciling, cancelled, unconfirmed, reloaded
        case needsName(String), imported(InterfaceName), saved(InterfaceName), failed(StatusMessage)
    }
    private struct ImportConfirmation {
        let name: InterfaceName
        let displayName: ConfigurationDisplayName
        let revision: String
    }
    private struct PendingImport {
        let file: ConfigurationImportFile
        let displayName: ConfigurationDisplayName
    }
    private(set) var listState: ListState = .idle
    private(set) var configurations: [StoredConfiguration] = []
    private(set) var unavailableConfigurations: [UnavailableConfiguration] = []
    private(set) var refreshGeneration: UInt64 = 0
    private(set) var listFeedback: StatusMessage?
    var listError: String? { listFeedback?.text }
    private(set) var importState: ImportState = .idle
    private(set) var lastImportedName: String?
    var proposedName = ""
    private(set) var isPerformingAction = false
    private(set) var actionFeedback: [String: StatusMessage] = [:]
    var actionErrors: [String: String] { actionFeedback.mapValues(\.text) }
    @ObservationIgnored private let fetchDetails: @Sendable (InterfaceName) async throws -> ConfigurationDetails
    @ObservationIgnored private let readSource: @Sendable (InterfaceName) async throws -> ConfigurationSource
    @ObservationIgnored private let renameConfiguration: @Sendable (InterfaceName, ConfigurationDisplayName, String) async throws -> StoredConfiguration
    @ObservationIgnored private let saveConfiguration: @Sendable (InterfaceName, Data, String) async throws -> StoredConfiguration
    @ObservationIgnored private let deleteConfiguration: @Sendable (InterfaceName, String) async throws -> Void
    @ObservationIgnored private var pending: PendingImport?
    @ObservationIgnored private var awaitingConfirmation: ImportConfirmation?
    @ObservationIgnored private let readFile: @Sendable (URL) async throws -> ConfigurationImportFile
    @ObservationIgnored private let list: @Sendable () async throws -> ConfigurationList
    @ObservationIgnored private let importConfiguration: @Sendable (Data, InterfaceName, ConfigurationDisplayName) async throws -> StoredConfiguration

    init(readFile: @escaping @Sendable (URL) async throws -> ConfigurationImportFile,
         list: @escaping @Sendable () async throws -> ConfigurationList,
         importConfiguration: @escaping @Sendable (Data, InterfaceName, ConfigurationDisplayName) async throws -> StoredConfiguration,
         details: @escaping @Sendable (InterfaceName) async throws -> ConfigurationDetails = { _ in throw ConfigurationClientError.rejected(.unsupportedAction) },
         readSource: @escaping @Sendable (InterfaceName) async throws -> ConfigurationSource = { _ in throw ConfigurationClientError.rejected(.unsupportedAction) },
         rename: @escaping @Sendable (InterfaceName, ConfigurationDisplayName, String) async throws -> StoredConfiguration = { _, _, _ in throw ConfigurationClientError.rejected(.unsupportedAction) },
         save: @escaping @Sendable (InterfaceName, Data, String) async throws -> StoredConfiguration = { _, _, _ in throw ConfigurationClientError.rejected(.unsupportedAction) },
         delete: @escaping @Sendable (InterfaceName, String) async throws -> Void = { _, _ in throw ConfigurationClientError.rejected(.unsupportedAction) }) {
        self.readFile = readFile; self.list = list; self.importConfiguration = importConfiguration
        fetchDetails = details; self.readSource = readSource; renameConfiguration = rename
        saveConfiguration = save; deleteConfiguration = delete
    }

    convenience init() {
        let client = try? HelperConfigurationClient.live()
        self.init(readFile: { try await Self.readSelectedFile($0) }, list: {
            guard let client else { throw HelperClientError.peerRejected }
            return try await client.list()
        }, importConfiguration: { source, name, displayName in
            guard let client else { throw HelperClientError.peerRejected }
            return try await client.importConfiguration(source, name: name, displayName: displayName)
        }, details: { name in
            guard let client else { throw HelperClientError.peerRejected }
            return try await client.details(name)
        }, readSource: { name in
            guard let client else { throw HelperClientError.peerRejected }
            return try await client.readSource(name)
        }, rename: { name, displayName, revision in
            guard let client else { throw HelperClientError.peerRejected }
            return try await client.rename(name, displayName: displayName, expectedRevision: revision)
        }, save: { name, source, revision in
            guard let client else { throw HelperClientError.peerRejected }
            return try await client.save(name, source: source, expectedRevision: revision)
        }, delete: { name, revision in
            guard let client else { throw HelperClientError.peerRejected }
            try await client.delete(name, expectedRevision: revision)
        })
    }

    var canPerformActions: Bool { !isImporting && !needsName && !isPerformingAction && listState != .loading }

    func details(_ name: InterfaceName) async throws -> ConfigurationDetails { try await fetchDetails(name) }

    func makeEditor(for configuration: StoredConfiguration) -> ConfigurationEditorModel {
        makeEditor(for: configuration.reference)
    }

    func makeEditor(for configuration: ConfigurationReference) -> ConfigurationEditorModel {
        ConfigurationEditorModel(configuration: configuration, readSource: readSource, save: { [self] name, source, revision in
            try await save(name, source: source, expectedRevision: revision)
        }) { [weak self] record in
            self?.accept(record)
        }
    }

    private func save(_ name: InterfaceName, source: Data, expectedRevision: String) async throws -> StoredConfiguration {
        guard canPerformActions else { throw HelperClientError.busy }
        isPerformingAction = true
        defer { isPerformingAction = false }
        return try await saveConfiguration(name, source, expectedRevision)
    }

    @discardableResult
    func rename(_ configuration: StoredConfiguration, to rawName: String) async -> Bool {
        guard canPerformActions else { return false }
        isPerformingAction = true
        actionFeedback[configuration.id] = nil
        defer { isPerformingAction = false }
        do {
            let displayName = try ConfigurationDisplayName(rawName)
            let record = try await renameConfiguration(configuration.interfaceName, displayName, configuration.revision)
            accept(record)
            return true
        } catch {
            actionFeedback[configuration.id] = Self.feedback(for: error)
            return false
        }
    }

    @discardableResult
    func delete(_ configuration: StoredConfiguration) async -> Bool {
        await delete(configuration.reference)
    }

    @discardableResult
    func delete(_ configuration: ConfigurationReference) async -> Bool {
        guard canPerformActions else { return false }
        isPerformingAction = true
        actionFeedback[configuration.id] = nil
        defer { isPerformingAction = false }
        do {
            try await deleteConfiguration(configuration.interfaceName, configuration.revision)
            configurations.removeAll { $0.interfaceName == configuration.interfaceName }
            unavailableConfigurations.removeAll { $0.repairReference?.interfaceName == configuration.interfaceName }
            return true
        } catch {
            actionFeedback[configuration.id] = Self.feedback(for: error)
            return false
        }
    }

    private func accept(_ record: StoredConfiguration) {
        unavailableConfigurations.removeAll { $0.repairReference?.interfaceName == record.interfaceName }
        if let index = configurations.firstIndex(where: { $0.interfaceName == record.interfaceName }) {
            configurations[index] = record
        } else { configurations.append(record) }
        // Metadata changes also invalidate details even when the source revision is unchanged.
        refreshGeneration &+= 1
    }

    var isImporting: Bool { importState == .reading || importState == .importing || importState == .reconciling }
    var needsName: Bool { if case .needsName = importState { true } else { false } }
    var canChooseFile: Bool { !isImporting && !needsName && !isPerformingAction && listState != .loading }
    var nameExplanation: String { if case .needsName(let text) = importState { text } else { "" } }

    func refresh() async {
        guard !isImporting, !isPerformingAction, listState != .loading else { return }
        await reload()
        // A fresh attempt must retry detail failures even when the source bytes are unchanged.
        refreshGeneration &+= 1
    }

    private func reload() async {
        guard listState != .loading else { return }
        let previousState = listState
        let previousFeedback = listFeedback
        listState = .loading
        listFeedback = nil
        do {
            let snapshot = try await list()
            configurations = snapshot.configurations
            unavailableConfigurations = snapshot.unavailableConfigurations
            listState = .loaded
            if let expected = awaitingConfirmation,
               configurations.contains(where: { $0.interfaceName == expected.name && $0.displayName == expected.displayName && $0.revision == expected.revision }) {
                awaitingConfirmation = nil
                markImported(expected.name)
            }
        } catch HelperClientError.busy {
            // The shared client may be serving a detail or editor request. No list was read.
            listState = previousState
            listFeedback = previousFeedback
        } catch {
            listState = .unavailable
            listFeedback = Self.feedback(for: error)
        }
    }

    func importFile(_ url: URL) async {
        guard canChooseFile else { return }
        importState = .reading
        lastImportedName = nil
        awaitingConfirmation = nil
        pending = nil
        if ConfigurationImportFile.isSystemConfiguration(url) {
            await reload()
            importState = listState == .loaded ? .reloaded : .failed(listFeedback ?? StatusMessage("无法重新载入系统配置。", tone: .error))
            return
        }
        do {
            let file = try await readFile(url)
            try await Self.validate(file.source)
            pending = PendingImport(file: file, displayName: try ConfigurationDisplayName(file.suggestedName))
            proposedName = file.suggestedName
            if let name = try? InterfaceName(proposedName) { await submit(name) }
            else { importState = .needsName("原文件名不符合接口命名规则，请输入接口名称。") }
        } catch is CancellationError { pending = nil; importState = .cancelled }
        catch { pending = nil; importState = .failed(Self.feedback(for: error)) }
    }

    func confirmName(_ raw: String) async {
        guard needsName, pending != nil, listState != .loading else { return }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let name = try? InterfaceName(trimmed) else {
            importState = .needsName("使用 1–15 个英文字母、数字、连字符或下划线，以字母开头，避开系统接口名称。")
            return
        }
        proposedName = trimmed
        await submit(name)
    }

    func dismissNamePrompt() {
        guard needsName else { return }
        cancelImport()
    }

    func fileSelectionFailed(_ error: any Error) {
        guard !isImporting else { return }
        pending = nil
        awaitingConfirmation = nil
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain && error.code == CocoaError.userCancelled.rawValue {
            importState = .cancelled
        } else {
            importState = .failed(StatusMessage("无法选择配置文件，请重新选择可访问的 .conf 文件。", tone: .error))
        }
    }

    func cancelImport() {
        guard !isImporting else { return }
        pending = nil
        awaitingConfirmation = nil
        importState = .cancelled
    }

    private func submit(_ name: InterfaceName) async {
        guard let draft = pending else { return }
        let file = draft.file
        let expected = ImportConfirmation(name: name, displayName: draft.displayName, revision: ConfigurationRevision.digest(file.source))
        importState = .importing
        do {
            _ = try await importConfiguration(file.source, name, draft.displayName)
            pending = nil
            awaitingConfirmation = expected
            await reload()
            if awaitingConfirmation != nil { importState = .saved(name) }
        } catch ConfigurationClientError.rejected(.nameConflict) {
            importState = .needsName("已存在同名接口，原配置已保留。请输入其他名称。")
        } catch ConfigurationClientError.rejected(.displayNameConflict) {
            pending = nil
            importState = .failed(StatusMessage("显示名称已存在，未覆盖原配置。请修改文件名或已有配置的显示名称后重新导入。", tone: .warning))
        } catch let error as ConfigurationClientError {
            if error == .rejected(.unconfirmed) { await reconcile(expected) }
            else { pending = nil; importState = .failed(Self.feedback(for: error)) }
        } catch {
            // Once a request is sent, timeout/cancellation is not proof the write failed.
            await reconcile(expected)
        }
    }

    private func reconcile(_ expected: ImportConfirmation) async {
        pending = nil
        awaitingConfirmation = expected
        importState = .reconciling
        await reload()
        if awaitingConfirmation != nil { importState = .unconfirmed }
    }

    private func markImported(_ name: InterfaceName) {
        importState = .imported(name)
        lastImportedName = name.value
    }

    var importMessage: String? {
        importFeedback?.text
    }

    var importFeedback: StatusMessage? {
        switch importState {
        case .idle: nil
        case .reading: StatusMessage("正在读取并校验配置…", tone: .information)
        case .needsName: nil
        case .importing: StatusMessage("正在通过可信后端助手保存配置…", tone: .information)
        case .reconciling: StatusMessage("正在重新查询接口列表，确认导入结果…", tone: .information)
        case .cancelled: StatusMessage("已取消导入。", tone: .neutral)
        case .reloaded: StatusMessage("所选文件位于 /etc/wireguard，已通过助手重新载入配置列表。", tone: .success)
        case .imported(let name): StatusMessage("接口 \(name.value) 已加入列表。导入不会自动连接。", tone: .success)
        case .saved(let name): StatusMessage("接口 \(name.value) 已保存，但列表尚未更新，请重新载入。", tone: .warning)
        case .unconfirmed: StatusMessage("导入结果尚未确认。请重新载入接口列表后检查，不会自动重复导入。", tone: .warning)
        case .failed(let feedback): feedback
        }
    }

    static func feedback(for error: any Error) -> StatusMessage {
        let tone: StatusTone
        if let error = error as? HelperClientError {
            tone = .operationFailure(error)
        } else if let error = error as? ConfigurationClientError {
            switch error {
            case .rejected(.configurationConflict), .rejected(.nameConflict), .rejected(.displayNameConflict),
                 .rejected(.notFound), .rejected(.unconfirmed), .rejected(.deadlineExpired): tone = .warning
            default: tone = .error
            }
        } else if let error = error as? ConfigurationImportFileError, error == .changed {
            tone = .warning
        } else {
            tone = .error
        }
        return StatusMessage(message(for: error), tone: tone)
    }

    @concurrent nonisolated private static func readSelectedFile(_ url: URL) async throws -> ConfigurationImportFile {
        guard url.pathExtension.caseInsensitiveCompare("conf") == .orderedSame else { throw ConfigurationImportFileError.unreadable }
        let file = try ConfigurationImportFile.read(url)
        return file
    }
    @concurrent nonisolated private static func validate(_ source: Data) async throws {
        try Task.checkCancellation()
        _ = try ConfigurationParser.parse(source)
    }

    static func message(for error: any Error) -> String {
        if error is ConfigurationDisplayNameError { return "配置显示名称需为 1–80 个字符，且不能包含斜杠。" }
        if let error = error as? ConfigurationParseError {
            if case .line(let line) = error.location { return "配置第 \(line) 行无效，请检查字段和值。" }
            return "配置内容无效，请检查 Interface 和 Peer 配置。"
        }
        if let error = error as? ConfigurationImportFileError {
            switch error {
            case .tooLarge: return "配置文件超过 256 KiB，无法导入。"
            case .changed: return "读取期间文件发生变化，请重新选择。"
            case .notRegularFile: return "请选择普通的 .conf 配置文件。"
            case .unreadable: return "无法读取文件，请选择可访问的 .conf 配置文件。"
            }
        }
        if let error = error as? ConfigurationClientError {
            switch error {
            case .rejected(.configurationConflict): return "磁盘配置已发生变化。草稿已保留，请重新载入后核对。"
            case .rejected(.notFound): return "配置已不存在，请重新载入列表。"
            case .rejected(.unconfirmed): return "操作结果尚未确认，请重新载入核实；不会自动重发。"
            case .rejected(.unsupportedAction): return "助手尚未启用此操作，请检查助手版本与运行状态。"
            case .rejected(.invalidConfiguration): return "助手校验未通过，请检查配置内容。"
            case .rejected(.nameConflict): return "已存在同名接口，未覆盖原配置。"
            case .rejected(.displayNameConflict): return "显示名称已存在，请使用其他名称。"
            case .rejected(.capacityExceeded): return "配置数量或列表大小超过限制。"
            case .rejected(.storageUnavailable): return "无法访问配置目录，请检查目录和文件权限。"
            default: return "助手未能完成请求，请重新检测运行状态。"
            }
        }
        if let error = error as? HelperClientError {
            switch error {
            case .peerRejected: return "助手身份与当前 App 不匹配，请在设置中检查助手状态。"
            case .timedOut: return "助手响应超时，请重新载入。"
            default: return "无法连接助手，配置列表尚未确认。请在设置中检查助手状态。"
            }
        }
        return "操作未完成，请重新检测助手状态。"
    }
}
