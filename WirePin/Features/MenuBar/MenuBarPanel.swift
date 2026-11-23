import SwiftUI
import WirePinCore

struct MenuBarPanel: View {
    @AppStorage(MenuAppearancePreference.focusRingKey) private var showsKeyboardFocusRing = false
    @Binding var selection: WorkspaceSelection?
    var model: ApplicationModel = .shared
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            MenuBarPanelContent(presentation: presentation, summary: summary(at: context.date), rows: rows, toggle: toggle,
                openWorkspace: openWorkspace, quit: { NSApp.terminate(nil) })
        }
            .focusEffectDisabled(!showsKeyboardFocusRing)
            .onAppear {
                NSApp.activate()
                model.start()
                if model.helper.health.displayState == .responding {
                    Task { await model.refresh() }
                }
            }
            .onExitCommand { dismiss() }
    }

    private var presentation: MenuBarPresentation {
        MenuBarPresentation(helperStatus: model.helper.health.serviceStatus, listState: model.configurations.listState,
            configurationCount: model.configurations.configurations.count,
            unavailableConfigurations: model.configurations.unavailableConfigurations, listError: model.configurations.listError,
            feedback: model.feedback)
    }

    private var rows: [MenuBarPanelContent.Row] {
        model.configurations.configurations.map {
            .init(name: $0.interfaceName, title: $0.displayName.value, state: model.state(for: $0.interfaceName),
                  enabled: model.canOperate($0.interfaceName), tone: model.statusTone(for: $0.interfaceName))
        }
    }

    private func summary(at date: Date) -> MenuBarPanelContent.Summary {
        let status = MenuBarPresentation.summary(for: model.tunnel)
        let name = status.subject
        let title = model.configurations.configurations.first { $0.interfaceName == name }?.displayName.value ?? name?.value
        return .init(state: status.state, subject: title, activeName: model.tunnel.active?.name,
                     allowedAddresses: MenuBarPresentation.allowedAddresses(for: model.tunnel, statistics: model.statistics,
                         unavailable: model.statisticsUnavailable, at: date),
                     canDisconnect: model.tunnel.active.map { model.canOperate($0.name) } ?? false)
    }

    private func toggle(_ name: InterfaceName) {
        Task { await model.toggle(name) }
        dismiss()
    }

    private func openWorkspace() {
        selection = nil
        openWindow.showWorkspace()
        dismiss()
        NSApp.activate()
    }
}

struct MenuBarPanelContent: View {
    struct Row: Identifiable {
        let name: InterfaceName
        let title: String
        let state: TunnelState
        let enabled: Bool
        let tone: StatusTone
        var id: InterfaceName { name }
    }

    struct Summary {
        let state: TunnelState
        let subject: String?
        let activeName: InterfaceName?
        let allowedAddresses: String?
        let canDisconnect: Bool
    }

    let presentation: MenuBarPresentation
    let summary: Summary
    let rows: [Row]
    let toggle: (InterfaceName) -> Void
    let openWorkspace: () -> Void
    let quit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch presentation.content {
            case .checking:
                hint("正在检查可信后端助手…")
            case .notice(let notice):
                warning(notice)
            case .loadingConfigurations:
                hint("正在载入配置…")
            case .empty:
                VStack(alignment: .leading, spacing: 2) {
                    Text("尚无本机配置").font(.system(size: 13, weight: .medium))
                    Text("从本机配置目录载入").font(.system(size: 12)).foregroundStyle(.secondary)
                        .help("配置目录：/etc/wireguard")
                }.padding(.horizontal, 12).padding(.vertical, 7)
            case .interfaces(let notice):
                if let notice { warning(notice) }
                runtimeSummary
                divider
                Text("接口").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.bottom, 3)
                if rows.count > 6 {
                    ScrollView { interfaceRows }.frame(height: 156)
                } else { interfaceRows }
            }
            divider
            MenuCommand(title: "打开 WirePin…", symbol: "sidebar.left", action: openWorkspace)
                .accessibilityIdentifier("menu.openWorkspace")
            MenuCommand(title: "退出 WirePin", symbol: "rectangle.portrait.and.arrow.right", shortcut: "⌘Q", action: quit)
                .keyboardShortcut("q").accessibilityIdentifier("menu.quit")
        }
        .padding(5)
        .frame(width: 216, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .modifier(MenuGlass())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("menu.panel")
    }

    private var divider: some View { Divider().padding(.horizontal, 7).padding(.vertical, 5) }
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
    private var runtimeSummary: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text("状态：").foregroundStyle(.secondary)
                Text(summary.state.title).fontWeight(.medium).fixedSize()
                Spacer(minLength: 4)
                if let name = summary.activeName {
                    Button { toggle(name) } label: { Label("断开", systemImage: "power") }
                        .controlSize(.small).disabled(!summary.canDisconnect)
                        .accessibilityIdentifier("menu.disconnect")
                }
            }
            if let subject = summary.subject { Text(subject).foregroundStyle(.secondary).lineLimit(1) }
            if let addresses = summary.allowedAddresses {
                Text("允许地址：" + addresses).font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary).lineLimit(2)
                    .help("活动接口的允许地址摘要，不代表全部系统路由。")
            }
        }
        .font(.system(size: 12)).padding(.horizontal, 12).padding(.top, 5).padding(.bottom, 4)
    }
    private var interfaceRows: some View {
        VStack(spacing: 0) {
            ForEach(rows) { row in MenuInterfaceRow(row: row) { toggle(row.name) } }
        }
    }
}

private struct MenuInterfaceRow: View {
    let row: MenuBarPanelContent.Row
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Circle().fill(row.tone.color).frame(width: 8, height: 8)
                Text(row.title).lineLimit(1)
                Spacer(minLength: 8)
                Text(row.state.title).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(hovering && row.enabled ? Color.white.opacity(0.9) : Color.primary).fixedSize()
            }
            .contentShape(Rectangle()).padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .background(hovering && row.enabled ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .font(.system(size: 13)).foregroundStyle(hovering && row.enabled ? Color.white : Color.primary)
        .buttonStyle(.plain).disabled(!row.enabled).onHover { hovering = $0 }
        .accessibilityLabel(row.title).accessibilityValue(row.state.title)
        .accessibilityIdentifier("menu.interface." + row.name.value)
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
