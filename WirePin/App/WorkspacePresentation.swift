import SwiftUI

extension OpenWindowAction {
    @MainActor func showWorkspace() {
        NSApp.setActivationPolicy(.regular)
        self(id: "workspace")
    }
}
