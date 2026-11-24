import SwiftUI
import WirePinCore

enum WorkspaceRefreshTarget: Equatable {
    case interfaces, logs, service

    init?(selection: WorkspaceSelection?) {
        switch selection {
        case nil, .interface: self = .interfaces
        case .logs: self = .logs
        case .service: self = .service
        case .about: return nil
        }
    }

    var title: String {
        switch self {
        case .interfaces: "重新载入接口"
        case .logs: "重新载入日志"
        case .service: "重新检测助手"
        }
    }

    var help: String { self == .interfaces ? "重新载入接口列表" : title }
    var accessibilityIdentifier: String {
        switch self {
        case .interfaces: "workspace.configurations.refresh"
        case .logs: "workspace.logs.refresh"
        case .service: "workspace.service.refresh"
        }
    }

    func isBusy(interfaces: Bool, logs: Bool, service: Bool) -> Bool {
        switch self {
        case .interfaces: interfaces
        case .logs: logs
        case .service: service
        }
    }
}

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
            if case .interface(let name) = selection,
               let configuration = configurations.configurations.first(where: { $0.id == name }) {
                ToolbarItem(placement: .primaryAction) {
                    ConfigurationActionsView(configuration: configuration, model: configurations)
                        .disabled(model.tunnel.operationID != nil || helper.isRunning)
                }
            } else if case .interface(let name) = selection,
                      let reference = configurations.unavailableConfigurations.compactMap(\.repairReference).first(where: { $0.id == name }) {
                ToolbarItem(placement: .primaryAction) {
                    ConfigurationActionsView(repairing: reference, model: configurations)
                        .disabled(model.tunnel.operationID != nil || helper.isRunning)
                }
            }
            if let target = WorkspaceRefreshTarget(selection: selection) {
                ToolbarItem(placement: .primaryAction) {
                    Button { Task { await refresh(target) } } label: {
                        Label(target.title, systemImage: "arrow.clockwise")
                    }
                    .help(target.help)
                    .disabled(target.isBusy(
                        interfaces: configurations.listState == .loading || configurations.isImporting || configurations.isPerformingAction || model.submitting,
                        logs: LogModel.shared.busy,
                        service: helper.health.showsCheckProgress || helper.isRunning
                    ))
                    .accessibilityIdentifier(target.accessibilityIdentifier)
                }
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
        .onChange(of: configurations.configurations.map(\.id) + configurations.unavailableConfigurations.compactMap { $0.repairReference?.id }) { _, ids in
            if configurations.listState == .loaded { selection = WorkspaceSelection.reconciled(selection, available: ids) }
        }
        .onChange(of: configurations.lastImportedName) { _, name in
            if let name { selection = .interface(name) }
        }
        .background(WorkspaceWindowConfiguration(onWindowAttached: onWindowAttached) { height in
            if windowChromeHeight != height { windowChromeHeight = height }
        })
    }

    private func refresh(_ target: WorkspaceRefreshTarget) async {
        switch target {
        case .interfaces: await configurations.refresh(); await model.refresh()
        case .logs: await LogModel.shared.refresh()
        case .service:
            await helper.health.recheck()
            if helper.health.state == .responding { await model.refresh() }
        }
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
                if configurations.configurations.isEmpty && configurations.unavailableConfigurations.isEmpty {
                    Text(configurations.listState == .loaded ? "尚未导入配置" : "接口列表尚未就绪")
                        .font(.caption).foregroundStyle(.secondary).selectionDisabled()
                }
                ForEach(configurations.unavailableConfigurations, id: \.fileName) { configuration in
                    if let reference = configuration.repairReference {
                        UnavailableConfigurationRow(configuration: configuration)
                            .tag(WorkspaceSelection.interface(reference.id))
                            .accessibilityIdentifier("workspace.interface." + reference.id)
                    } else {
                        UnavailableConfigurationRow(configuration: configuration).selectionDisabled()
                    }
                }
                if configurations.listState == .unavailable && (!configurations.configurations.isEmpty || !configurations.unavailableConfigurations.isEmpty) {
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
            } else if let reference = configurations.unavailableConfigurations.compactMap(\.repairReference).first(where: { $0.id == name }) {
                PageScrollView {
                    ConfigurationHeader(name: reference.displayName.value, status: "配置无效",
                        symbol: "exclamationmark.circle", tone: .error, actionTitle: "连接", canOperate: false) { }
                    ContentUnavailableView("配置无法解析", systemImage: "exclamationmark.triangle",
                        description: Text("请在右上角的配置操作中编辑原文修复，或删除此配置。"))
                }
                    .accessibilityIdentifier("workspace.configuration.invalid")
            } else {
                ContentUnavailableView("配置不在当前列表中", systemImage: "network", description: Text("请重新载入接口列表。"))
            }
        case .service:
            SettingsView(helper: helper, configurations: configurations)
        case .logs:
            LogView(openSettings: { selection = .service })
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
