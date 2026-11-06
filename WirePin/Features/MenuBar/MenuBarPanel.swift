import SwiftUI

struct MenuBarPanel: View {
    @AppStorage(MenuAppearancePreference.focusRingKey) private var showsKeyboardFocusRing = false
    @Binding var selection: WorkspaceSelection?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            MenuCommand(title: "打开 WirePin…", symbol: "sidebar.left") { openWorkspace() }
                .accessibilityIdentifier("menu.openWorkspace")
            MenuCommand(title: "退出 WirePin", symbol: "rectangle.portrait.and.arrow.right", shortcut: "⌘Q", action: { NSApp.terminate(nil) })
                .keyboardShortcut("q")
                .accessibilityIdentifier("menu.quit")
        }
        .padding(5)
        .frame(width: 216, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .modifier(MenuGlass())
        .focusEffectDisabled(!showsKeyboardFocusRing)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("menu.panel")
        .onAppear { NSApp.activate() }
        .onExitCommand { dismiss() }
    }

    private func openWorkspace() {
        selection = nil
        openWindow.showWorkspace()
        dismiss()
        NSApp.activate()
    }

}

private struct MenuCommand: View {
    let title: String
    let symbol: String
    var shortcut: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let highlighted = hovering
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 12)).frame(width: 12)
                Text(title).lineLimit(1)
                Spacer(minLength: 8)
                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 11))
                        .fixedSize()
                        .foregroundStyle(highlighted ? Color.white.opacity(0.65) : Color.secondary.opacity(0.65))
                }
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 26, maxHeight: 26, alignment: .leading)
            .contentShape(Rectangle())
            .background(highlighted ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .font(.system(size: 12))
        .foregroundStyle(highlighted ? Color.white : Color.primary)
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
    }
}

private struct MenuGlass: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}
