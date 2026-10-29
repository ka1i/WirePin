import AppKit

@MainActor
final class AppLifecycle: NSObject, NSApplicationDelegate {
    static let isTestHost = NSClassFromString("XCTestCase") != nil
    private var instanceLock: SingleInstanceLock?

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
