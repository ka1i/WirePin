import SwiftUI

struct ConfigurationOverviewView: View {
    let configurations: ConfigurationWorkspaceModel
    let health: HelperHealthModel
    let openSettings: () -> Void

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                content
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 520)
                    .padding(24)
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch health.displayState {
        case .unchecked, .checking:
            ProgressView("正在检查可信后端助手…")
        case .failed:
            ContentUnavailableView {
                Label("可信后端助手暂不可用", systemImage: "server.rack")
            } description: {
                Text(health.serviceStatus.detail)
            } actions: {
                Button("打开设置", action: openSettings)
            }
        case .responding:
            switch configurations.listState {
            case .idle, .loading:
                ProgressView("正在载入配置…")
            case .unavailable:
                ContentUnavailableView {
                    Label("无法载入接口", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(configurations.listError ?? "接口列表尚未读取，请重新载入。")
                } actions: {
                    Button("打开设置", action: openSettings)
                }
            case .loaded:
                if configurations.configurations.isEmpty && configurations.unavailableConfigurations.isEmpty {
                    ContentUnavailableView {
                        Label("未发现可用配置", systemImage: "folder")
                    } description: {
                        Text("在设置中导入 WireGuard 配置。")
                    } actions: {
                        Button("打开设置", action: openSettings)
                    }
                } else {
                    ContentUnavailableView("请选择左侧接口", systemImage: "sidebar.left",
                        description: Text("从侧栏选择接口以查看详情。"))
                }
            }
        }
    }
}
