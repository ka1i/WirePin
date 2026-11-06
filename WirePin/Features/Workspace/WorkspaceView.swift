import SwiftUI
import WirePinCore

struct WorkspaceView: View {
    @Binding var selection: WorkspaceSelection?
    var onWindowAttached: @MainActor (NSWindow) -> Void = { _ in }
    @State private var windowChromeHeight: CGFloat?
    @State private var showsHelperSetup = false
    @State private var helper = HelperModel()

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
        .task {
            if !AppLifecycle.isTestHost,
               let installation = try? HelperInstallation(appIdentifier: HelperServiceIdentity.appIdentifier) {
                showsHelperSetup = HelperSetupPolicy.shouldOfferSetup(
                    helperPresent: FileManager.default.fileExists(atPath: installation.helperPath), defaults: .standard)
            }
        }
        .alert("安装可信后端助手？", isPresented: $showsHelperSetup) {
            Button("安装") { selection = .service; Task { await helper.install() } }
            Button("稍后", role: .cancel) { }
        } message: {
            Text("管理 WireGuard 接口需要安装可信后端助手，并由 macOS 请求管理员授权。你也可以稍后在设置中安装。")
        }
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
            } actions: {
                Button("打开设置") { selection = .service }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        case .service:
            SettingsView()
        case .logs:
            PageScrollView {
                Text("日志尚不可用").font(.headline)
            }
        case .about:
            AboutView()
        }
    }
}

#Preview {
    @Previewable @State var selection: WorkspaceSelection?
    WorkspaceView(selection: $selection)
        .frame(width: 1_024, height: 600)
}
