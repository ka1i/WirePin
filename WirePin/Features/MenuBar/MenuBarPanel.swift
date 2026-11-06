import SwiftUI
import WirePinCore

struct MenuBarPanel: View {
    @AppStorage(MenuAppearancePreference.focusRingKey) private var showsKeyboardFocusRing = false
    @State private var health = HelperHealthModel()
    @Binding var selection: WorkspaceSelection?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch presentation.content {
            case .checking:
                hint("正在检查可信后端助手…")
            case .notice(let notice):
                warning(notice)
            case .ready:
                EmptyView()
            }
            Divider().padding(.horizontal, 7).padding(.vertical, 5)
            MenuCommand(title: "打开 WirePin…", symbol: "sidebar.left", action: openWorkspace)
                .accessibilityIdentifier("menu.openWorkspace")
            MenuCommand(title: "退出 WirePin", symbol: "rectangle.portrait.and.arrow.right", shortcut: "⌘Q", action: { NSApp.terminate(nil) })
                .keyboardShortcut("q").accessibilityIdentifier("menu.quit")
        }
        .padding(5)
        .frame(width: 216, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .modifier(MenuGlass())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("menu.panel")
        .focusEffectDisabled(!showsKeyboardFocusRing)
        .onAppear { NSApp.activate() }
        .task {
            await health.refresh()
        }
        .onExitCommand { dismiss() }
    }

    private var presentation: MenuBarPresentation {
        MenuBarPresentation(helperStatus: health.serviceStatus)
    }

    private func openWorkspace() {
        selection = nil
        openWindow.showWorkspace()
        dismiss()
        NSApp.activate()
    }

    private func hint(_ title: String) -> some View {
        Text(title).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.vertical, 5)
    }

    private func warning(_ notice: MenuBarPresentation.Notice) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(notice.title, systemImage: notice.tone == .information ? "info.circle" : "exclamationmark.triangle")
                .foregroundStyle(notice.tone.color)
            if let detail = notice.detail, !detail.isEmpty { Text(detail).foregroundStyle(.secondary) }
        }
        .font(.caption).fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 5)
        .accessibilityElement(children: .combine).accessibilityIdentifier("menu.warning")
    }

}

private struct MenuCommand: View {
    let title: String
    let symbol: String
    var shortcut: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 12)).frame(width: 12)
                Text(title).lineLimit(1)
                Spacer(minLength: 8)
                if let shortcut {
                    Text(shortcut).font(.system(size: 11)).fixedSize()
                        .foregroundStyle(hovering ? Color.white.opacity(0.65) : Color.secondary.opacity(0.65))
                }
            }
            .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 26, maxHeight: 26, alignment: .leading)
            .contentShape(Rectangle())
            .background(hovering ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .font(.system(size: 12)).foregroundStyle(hovering ? Color.white : Color.primary)
        .buttonStyle(.plain).onHover { hovering = $0 }.accessibilityLabel(title)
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
