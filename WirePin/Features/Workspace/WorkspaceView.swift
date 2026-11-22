import SwiftUI
import WirePinCore

struct WorkspaceView: View {
    @Binding var selection: WorkspaceSelection?
    var onWindowAttached: @MainActor (NSWindow) -> Void = { _ in }
    @State private var windowChromeHeight: CGFloat?
    @State private var helperWasAvailable = false
    @State private var showsHelperSetup = false
    var model: ApplicationModel = .shared
    private var configurations: ConfigurationWorkspaceModel { model.configurations }
    private var helper: HelperModel { model.helper }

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
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { Task { await configurations.refresh(); await model.refresh() } } label: {
                    Label("重新载入接口", systemImage: "arrow.clockwise")
                }
                .help("重新载入接口列表")
                .disabled(configurations.listState == .loading || configurations.isImporting || model.submitting)
                .accessibilityIdentifier("workspace.configurations.refresh")
            }
        }
        .task {
            model.start()
            await configurations.refresh()
            if !AppLifecycle.isTestHost,
               let installation = try? HelperInstallation(appIdentifier: HelperServiceIdentity.appIdentifier) {
                showsHelperSetup = HelperSetupPolicy.shouldOfferSetup(
                    helperPresent: FileManager.default.fileExists(atPath: installation.helperPath), defaults: .standard)
            }
        }
        .alert("安装可信后端助手？", isPresented: $showsHelperSetup) {
            Button("安装") { selection = .service; Task { await helper.run(.repair) } }
            Button("稍后", role: .cancel) { }
        } message: {
            Text("管理 WireGuard 接口需要安装可信后端助手，并由 macOS 请求管理员授权。你也可以稍后使用设置中的“安装修复”。")
        }
        .onChange(of: helper.health.state) { _, state in
            if state == .responding {
                if !helperWasAvailable { Task { await configurations.refresh() } }
                helperWasAvailable = true
            } else if state != .checking { helperWasAvailable = false }
        }
        .onChange(of: configurations.lastImportedName) { _, name in
            if let name { selection = .interface(name) }
        }
        .background(WorkspaceWindowConfiguration(onWindowAttached: onWindowAttached) { height in
            if windowChromeHeight != height { windowChromeHeight = height }
        })
    }

    private var sidebar: some View {
        List(selection: $selection) {
            Section("接口") {
                ForEach(configurations.configurations) { configuration in
                    HStack(spacing: 8) {
                        Circle().fill(model.statusTone(for: configuration.interfaceName).color)
                            .frame(width: 8, height: 8)
                        Text(configuration.displayName.value).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(model.state(for: configuration.interfaceName).title)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                        .accessibilityElement(children: .combine)
                        .tag(WorkspaceSelection.interface(configuration.interfaceName.value))
                        .accessibilityIdentifier("workspace.interface." + configuration.interfaceName.value)
                }
                if configurations.configurations.isEmpty {
                    Text(configurations.listState == .loaded ? "尚未导入配置" : "接口列表尚未就绪")
                        .font(.caption).foregroundStyle(.secondary).selectionDisabled()
                }
                if configurations.unavailableCount > 0 {
                    Text("\(configurations.unavailableCount) 个配置无法读取")
                        .font(.caption).foregroundStyle(.secondary).selectionDisabled()
                }
                if configurations.listState == .unavailable && !configurations.configurations.isEmpty {
                    Text("列表未更新").font(.caption).foregroundStyle(StatusTone.warning.color).selectionDisabled()
                }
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
            ConfigurationOverviewView(configurations: configurations, health: helper.health) { selection = .service }
        case .interface(let name):
            if let record = configurations.configurations.first(where: { $0.interfaceName.value == name }) {
                ConfigurationDetailView(configuration: record, model: model, refreshGeneration: configurations.refreshGeneration)
                    .id(record.id)
            } else {
                ContentUnavailableView("配置不在当前列表中", systemImage: "network", description: Text("请重新载入接口列表。"))
            }
        case .service:
            SettingsView(helper: helper, configurations: configurations)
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
