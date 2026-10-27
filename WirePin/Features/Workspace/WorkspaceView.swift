import SwiftUI

struct WorkspaceView: View {
    @Binding var selection: WorkspaceSelection?
    var onWindowAttached: @MainActor (NSWindow) -> Void = { _ in }
    @State private var windowChromeHeight: CGFloat?

    var body: some View {
        GeometryReader { _ in
            NavigationSplitView {
                sidebar
            } detail: {
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(.background)
            }
            .navigationSplitViewStyle(.balanced)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .navigationTitle("隧舟 WirePin「\(selection?.title ?? "接口")」")
        }
        .frame(
            minWidth: WorkspaceWindowMetrics.minimumFrameWidth,
            minHeight: windowChromeHeight.map { max(0, WorkspaceWindowMetrics.minimumFrameHeight - $0) } ?? 0
        )
        .background(WorkspaceWindowConfiguration(onWindowAttached: onWindowAttached) { height in
            if windowChromeHeight != height { windowChromeHeight = height }
        })
    }

    private var sidebar: some View {
        List(selection: $selection) {
            Section("接口") {
                Text("尚未载入接口信息")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .selectionDisabled()
            }
            Section("应用") {
                Label("日志", systemImage: "doc.text")
                    .tag(WorkspaceSelection.logs)
                    .accessibilityIdentifier("workspace.navigation.logs")
                Label("设置", systemImage: "gearshape")
                    .tag(WorkspaceSelection.service)
                    .accessibilityIdentifier("workspace.navigation.service")
                Label("关于", systemImage: "info.circle")
                    .tag(WorkspaceSelection.about)
                    .accessibilityIdentifier("workspace.navigation.about")
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 210, ideal: 220, max: 300)
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case nil:
            ContentUnavailableView {
                Label("接口信息尚未就绪", systemImage: "network")
            } description: {
                Text("后台助手尚未接入，暂时无法读取接口信息。")
            } actions: {
                Button("打开设置…") { selection = .service }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        case .service:
            PageScrollView {
                Text("可信后台助手状态尚未确认").font(.headline)
                Text("可信后台助手负责管理 WireGuard 接口与网络配置。")
                    .foregroundStyle(.secondary)
            }
        case .logs:
            PageScrollView {
                Text("日志尚不可用").font(.headline)
            }
        case .about:
            PageScrollView {
                Text("关于页面暂未实现").font(.headline)
            }
        }
    }
}

#Preview {
    @Previewable @State var selection: WorkspaceSelection?
    WorkspaceView(selection: $selection)
        .frame(width: 1_024, height: 600)
}
