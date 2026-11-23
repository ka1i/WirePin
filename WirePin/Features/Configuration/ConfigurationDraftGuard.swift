import AppKit
import Foundation

/// The app's termination delegate calls `shared.canExit()` before terminating.
/// Editors register independently so one window cannot replace another window's guard.
@MainActor
final class ConfigurationDraftGuard {
    enum ExitState { case ready, dirty, busy }
    static let shared = ConfigurationDraftGuard()
    private var editors: [UUID: @MainActor () -> ExitState] = [:]
    private let confirmDiscard: @MainActor () -> Bool

    init(confirmDiscard: @escaping @MainActor () -> Bool = {
        let alert = NSAlert()
        alert.messageText = "放弃未保存的配置修改并退出？"
        alert.informativeText = "配置草稿或尚未核实的保存结果将不会保留。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "继续编辑")
        alert.addButton(withTitle: "放弃并退出")
        return alert.runModal() == .alertSecondButtonReturn
    }) { self.confirmDiscard = confirmDiscard }

    @discardableResult
    func register(_ state: @escaping @MainActor () -> ExitState) -> UUID {
        let token = UUID()
        editors[token] = state
        return token
    }

    func unregister(_ token: UUID) { editors.removeValue(forKey: token) }

    func canExit() -> Bool {
        let states = editors.values.map { $0() }
        if states.contains(where: { $0 == .busy }) { return false }
        if states.contains(where: { $0 == .dirty }) { return confirmDiscard() }
        return true
    }
}
