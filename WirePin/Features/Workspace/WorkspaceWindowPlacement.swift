import AppKit

@MainActor
final class WorkspaceWindowPlacement: NSObject {
    private let frameKey = "workspace.windowFrame"
    private weak var window: NSWindow?
    private let defaults: UserDefaults = {
        #if DEBUG
        if let mode = ProcessInfo.processInfo.environment["WIREPIN_UI_TEST_PREFERENCES"],
           let suite = UserDefaults(suiteName: "com.ixayda.WirePin.workspace-ui-tests") {
            if mode == "fresh" { suite.removeObject(forKey: "workspace.windowFrame") }
            return suite
        }
        #endif
        return .standard
    }()

    func attach(_ window: NSWindow) {
        guard self.window !== window else { return }
        let notifications = NotificationCenter.default
        notifications.removeObserver(self)
        self.window = window
        notifications.addObserver(self, selector: #selector(didBecomeKey(_:)), name: NSWindow.didBecomeKeyNotification, object: window)
        notifications.addObserver(self, selector: #selector(willEnterFullScreen(_:)), name: NSWindow.willEnterFullScreenNotification, object: window)
        notifications.addObserver(self, selector: #selector(willClose(_:)), name: NSWindow.willCloseNotification, object: window)
        notifications.addObserver(self, selector: #selector(willTerminate(_:)), name: NSApplication.willTerminateNotification, object: NSApp)
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, window === self.window else { return }
            let saved = self.defaults.string(forKey: self.frameKey).map(NSRectFromString)
            let primary = NSScreen.main ?? window.screen
            let screens = [primary].compactMap { $0 } + NSScreen.screens.filter { $0 !== primary }
            window.setFrame(WorkspaceWindowMetrics.restoredFrame(saved, visibleFrames: screens.map(\.visibleFrame)), display: false)
            if !AppLifecycle.isTestHost {
                NSApp.setActivationPolicy(.regular)
                NSApp.activate()
                window.makeKeyAndOrderFront(nil)
            }
        }
    }

    private func saveNormalFrame() {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        defaults.set(NSStringFromRect(window.frame), forKey: frameKey)
    }

    @objc private func didBecomeKey(_ notification: Notification) {
        window = notification.object as? NSWindow
    }

    @objc private func willEnterFullScreen(_ notification: Notification) {
        saveNormalFrame()
    }

    @objc private func willTerminate(_ notification: Notification) {
        saveNormalFrame()
    }

    @objc private func willClose(_ notification: Notification) {
        saveNormalFrame()
        window = nil
        if !AppLifecycle.isTestHost { NSApp.setActivationPolicy(.accessory) }
    }
}
