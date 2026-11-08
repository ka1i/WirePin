import SwiftUI
import UniformTypeIdentifiers

struct ConfigurationImportSection: View {
    let model: ConfigurationWorkspaceModel
    let health: HelperHealthModel
    @State private var choosingFile = false

    var body: some View {
        SectionCard(title: "配置") {
            SettingsControlRow(title: "WireGuard 配置", detail: "选择 .conf 文件，导入后不会自动连接。") {
                Button("导入配置…") { choosingFile = true }
                    .disabled(!model.canChooseFile || health.state != .responding)
                    .accessibilityIdentifier("settings.configuration.import")
            }
            if let feedback = model.importFeedback {
                HStack(spacing: 8) {
                    if model.isImporting { ProgressView().controlSize(.small) }
                    Text(feedback.text).font(.caption).foregroundStyle(feedback.tone.color).textSelection(.enabled)
                        .accessibilityIdentifier("settings.configuration.importStatus")
                }
            }
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [UTType(filenameExtension: "conf") ?? .plainText], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { Task { await model.importFile(url) } }
            case .failure(let error):
                model.fileSelectionFailed(error)
            }
        }
        .sheet(isPresented: Binding(get: { model.needsName }, set: { if !$0 { model.dismissNamePrompt() } })) {
            ConfigurationNameSheet(model: model)
        }
    }
}

private struct ConfigurationNameSheet: View {
    @Bindable var model: ConfigurationWorkspaceModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("设置接口名称").font(.headline)
            Text(model.nameExplanation).foregroundStyle(StatusTone.warning.color).fixedSize(horizontal: false, vertical: true)
            TextField("接口名称", text: $model.proposedName, prompt: Text("例如 wg0"))
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("configuration.import.name")
                .onSubmit { submit() }
            HStack {
                Spacer()
                Button("取消") { model.cancelImport() }.keyboardShortcut(.cancelAction)
                Button("导入") { submit() }.keyboardShortcut(.defaultAction)
                    .disabled(model.proposedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.listState == .loading)
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    private func submit() { Task { await model.confirmName(model.proposedName) } }
}
