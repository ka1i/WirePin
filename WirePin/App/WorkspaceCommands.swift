import SwiftUI

struct WorkspaceCommands: Commands {
    @Binding var selection: WorkspaceSelection?
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("关于隧舟 WirePin") { show(.about) }
        }
        CommandGroup(after: .appInfo) {
            Button("打开 WirePin") { show(nil) }
        }
        CommandGroup(replacing: .appSettings) {
            Button("设置…") { show(.service) }.keyboardShortcut(",")
        }
    }

    private func show(_ page: WorkspaceSelection?) {
        selection = page
        openWindow.showWorkspace()
        NSApp.activate()
    }
}
