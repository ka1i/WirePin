import SwiftUI
import WirePinCore

/// Place this in the selected configuration's toolbar; it does not install global commands.
struct ConfigurationActionsView: View {
    let configuration: ConfigurationReference
    let model: ConfigurationWorkspaceModel
    private let renameTarget: StoredConfiguration?
    @State private var sheet: Sheet?
    @State private var pendingDeletion: ConfigurationReference?
    @State private var showsDeleteError = false

    private enum Sheet: Identifiable {
        case rename(StoredConfiguration), edit(ConfigurationReference)
        var id: String {
            switch self {
            case .rename(let value): "rename-" + value.id
            case .edit(let value): "edit-" + value.id
            }
        }
    }

    init(configuration: StoredConfiguration, model: ConfigurationWorkspaceModel) {
        self.configuration = configuration.reference
        self.model = model
        renameTarget = configuration
    }

    init(repairing configuration: ConfigurationReference, model: ConfigurationWorkspaceModel) {
        self.configuration = configuration
        self.model = model
        renameTarget = nil
    }

    var body: some View {
        Menu {
            Button("编辑配置…") { sheet = .edit(configuration) }
            if let renameTarget { Button("修改显示名称…") { sheet = .rename(renameTarget) } }
            Divider()
            Button("删除配置…", role: .destructive) { pendingDeletion = configuration }
        } label: {
            Label("配置操作", systemImage: "ellipsis.circle")
        }
        .disabled(!model.canPerformActions)
        .accessibilityIdentifier("configuration.actions")
        .sheet(item: $sheet) { destination in
            switch destination {
            case .rename(let configuration): ConfigurationRenameSheet(configuration: configuration, model: model)
            case .edit(let configuration): ConfigurationSourceEditor(configuration: configuration, model: model)
            }
        }
        .confirmationDialog("删除配置？", item: $pendingDeletion, titleVisibility: .visible) { configuration in
            Button("停止并删除", role: .destructive) {
                Task { if !(await model.delete(configuration)) { showsDeleteError = true } }
            }
            Button("取消", role: .cancel) { }
        } message: { configuration in
            Text("将先停止接口 \(configuration.interfaceName.value)，再删除“\(configuration.displayName.value)”及其配置文件。此操作无法撤销。")
        }
        .alert("无法确认删除结果", isPresented: $showsDeleteError) {
            Button("好", role: .cancel) { }
        } message: {
            Text(model.actionErrors[configuration.id] ?? "请重新载入配置列表后核实。")
        }
    }
}

private struct ConfigurationRenameSheet: View {
    let configuration: StoredConfiguration
    let model: ConfigurationWorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var saving = false
    @State private var feedback: StatusMessage?

    init(configuration: StoredConfiguration, model: ConfigurationWorkspaceModel) {
        self.configuration = configuration
        self.model = model
        _name = State(initialValue: configuration.displayName.value)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("修改显示名称").font(.headline)
            Text("接口 \(configuration.interfaceName.value) 和配置文件名保持不变。")
                .foregroundStyle(.secondary)
            TextField("显示名称", text: $name).textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("configuration.rename.name")
                .onSubmit { submit() }
            if let feedback { Text(feedback.text).font(.callout).foregroundStyle(feedback.tone.color) }
            HStack {
                if saving { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { submit() }.keyboardShortcut(.defaultAction)
                    .disabled((try? ConfigurationDisplayName(name)) == nil)
            }
        }
        .padding(20)
        .frame(width: 420)
        .disabled(saving)
        .interactiveDismissDisabled(saving)
    }

    private func submit() {
        guard !saving else { return }
        saving = true
        feedback = nil
        Task {
            let saved = await model.rename(configuration, to: name)
            saving = false
            if saved { dismiss() }
            else { feedback = model.actionFeedback[configuration.id] ?? StatusMessage("名称尚未保存，请稍后重试。", tone: .warning) }
        }
    }
}
