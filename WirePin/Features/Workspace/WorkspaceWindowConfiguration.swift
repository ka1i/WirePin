import AppKit
import SwiftUI

struct WorkspaceWindowConfiguration: NSViewRepresentable {
    let onWindowAttached: @MainActor (NSWindow) -> Void
    let onChromeHeightChanged: @MainActor (CGFloat) -> Void

    func makeNSView(context: Context) -> WindowView {
        let view = WindowView()
        view.onWindowAttached = onWindowAttached
        view.onChromeHeightChanged = onChromeHeightChanged
        return view
    }

    func updateNSView(_ nsView: WindowView, context: Context) {
        nsView.onWindowAttached = onWindowAttached
        nsView.onChromeHeightChanged = onChromeHeightChanged
    }

    final class WindowView: NSView {
        private var layoutObservation: NSKeyValueObservation?
        private weak var measuredVisibleWindow: NSWindow?
        var onWindowAttached: (@MainActor (NSWindow) -> Void)?
        var onChromeHeightChanged: (@MainActor (CGFloat) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            layoutObservation = nil
            guard let window else { return }
            onWindowAttached?(window)

            layoutObservation = window.observe(\.contentLayoutRect, options: [.initial, .new]) {
                [weak self] observedWindow, _ in
                DispatchQueue.main.async { [weak self, weak observedWindow] in
                    guard let self, let observedWindow, self.window === observedWindow else { return }
                    if observedWindow.isVisible {
                        self.measuredVisibleWindow = observedWindow
                    } else if self.measuredVisibleWindow === observedWindow {
                        return
                    }
                    self.onChromeHeightChanged?(
                        max(0, observedWindow.frame.height - observedWindow.contentLayoutRect.height)
                    )
                }
            }
        }
    }
}
