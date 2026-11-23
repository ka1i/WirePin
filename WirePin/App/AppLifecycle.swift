import AppKit

@MainActor
final class AppLifecycle: NSObject, NSApplicationDelegate {
    static let isTestHost = NSClassFromString("XCTestCase") != nil
    private var instanceLock: SingleInstanceLock?
    private let exitRecovery = ExitRecovery()

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !Self.isTestHost else { return }
        ApplicationModel.shared.start()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !Self.isTestHost else { return .terminateNow }
        guard exitRecovery.pending == nil else { return .terminateLater }
        guard !ApplicationModel.shared.hasBlockingOperation else {
            let alert = NSAlert()
            alert.messageText = "操作正在进行，请稍后退出。"
            alert.runModal()
            return .terminateCancel
        }
        guard ConfigurationDraftGuard.shared.canExit() else { return .terminateCancel }
        let identifier: UUID
        do { identifier = try exitRecovery.begin() }
        catch {
            let alert = NSAlert()
            alert.messageText = "无法保存退出恢复标记，请稍后重试。"
            alert.runModal()
            return .terminateCancel
        }
        let completed = { [weak self] (confirmed: Bool) in
            guard self?.exitRecovery.finish(identifier, confirmed: confirmed) == true else { return }
            sender.reply(toApplicationShouldTerminate: true)
        }
        Task { @MainActor in completed(await ApplicationModel.shared.stopForExit()) }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(20))
            completed(false)
        }
        return .terminateLater
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        guard !Self.isTestHost else { return }
        do {
            let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let lock = SingleInstanceLock(url: directory.appending(path: "com.ixayda.WirePin/instance.lock"))
            guard try lock.acquire() else { exit(EXIT_SUCCESS) }
            instanceLock = lock
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "无法取得 WirePin 实例锁"
            alert.runModal()
            exit(EXIT_FAILURE)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        sender.setActivationPolicy(.regular)
        sender.activate()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
