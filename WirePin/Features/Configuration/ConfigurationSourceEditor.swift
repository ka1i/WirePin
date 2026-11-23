import SwiftUI
import WirePinCore

struct ConfigurationSourceEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var editor: ConfigurationEditorModel
    @State private var guardToken: UUID?
    @State private var discardAction: DiscardAction?
    @FocusState private var sourceIsFocused: Bool

    private enum DiscardAction { case close, reload }

    init(configuration: ConfigurationReference, model: ConfigurationWorkspaceModel) {
        // Each presented sheet owns one draft, independent of subsequent list refreshes.
        _editor = State(initialValue: model.makeEditor(for: configuration))
    }

    var body: some View {
        @Bindable var editor = editor
        VStack(alignment: .leading, spacing: 16) {
            Text("编辑配置 · \(editor.configuration.displayName.value)")
                .font(.headline)
                .lineLimit(1)
                .help(editor.configuration.displayName.value)
                .textSelection(.enabled)
            if editor.original != nil {
                TextEditor(text: $editor.draft)
                    .font(.system(.body, design: .monospaced))
                    .autocorrectionDisabled()
                    .privacySensitive()
                    .focused($sourceIsFocused)
                    .accessibilityLabel("WireGuard 配置原文")
                    .accessibilityIdentifier("configuration.editor.source")
                    .disabled(editor.isBusy || editor.needsVerification)
                    .padding(8)
                    .background(.background)
                    .clipShape(.rect(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let feedback = editor.feedback {
                    Text(feedback.text)
                        .font(.callout)
                        .foregroundStyle(feedback.tone.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("configuration.editor.message")
                }
            } else if editor.isBusy || editor.feedback == nil {
                ProgressView("正在读取配置…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("无法读取配置", systemImage: "exclamationmark.triangle")
                } description: {
                    if let feedback = editor.feedback {
                        Text(feedback.text).foregroundStyle(feedback.tone.color)
                    }
                } actions: {
                    Button("重新载入") { perform(.reload) }
                        .accessibilityIdentifier("configuration.editor.reload")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("保存仅更新配置文件，下次连接时生效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    if editor.original != nil {
                        Button("重新载入") { request(.reload) }
                            .accessibilityIdentifier("configuration.editor.reload")
                        if editor.needsVerification {
                            Button("核实保存结果") { Task { await editor.verifySave() } }
                                .accessibilityIdentifier("configuration.editor.verify")
                        }
                        if editor.isBusy { ProgressView().controlSize(.small) }
                    }
                    Spacer()
                    Button("关闭") { request(.close) }.keyboardShortcut(.cancelAction)
                    Button("保存") { Task { if await editor.save() { dismiss() } } }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut("s", modifiers: .command)
                        .disabled(!editor.canSave)
                        .accessibilityIdentifier("configuration.editor.save")
                }
                .disabled(editor.isBusy)
            }
        }
        .padding(20)
        .frame(minWidth: 560, idealWidth: 680, minHeight: 440, idealHeight: 540)
        .interactiveDismissDisabled(editor.isDirty || editor.isBusy || editor.needsVerification)
        .task {
            await editor.loadIfNeeded()
            sourceIsFocused = editor.original != nil
        }
        .onAppear {
            guard guardToken == nil else { return }
            let draft = self.editor
            guardToken = ConfigurationDraftGuard.shared.register { [weak draft] in draft?.exitState ?? .ready }
        }
        .onDisappear {
            if let guardToken { ConfigurationDraftGuard.shared.unregister(guardToken) }
            guardToken = nil
        }
        .alert("放弃未保存的修改？", item: $discardAction) { action in
            Button(action == .reload ? "放弃并重新载入" : "放弃并关闭", role: .destructive) { perform(action) }
            Button("继续编辑", role: .cancel) { }
        } message: { _ in
            Text("未保存的草稿和未核实的保存结果将不再保留。")
        }
    }

    private func request(_ action: DiscardAction) {
        if editor.isDirty || editor.needsVerification { discardAction = action }
        else { perform(action) }
    }

    private func perform(_ action: DiscardAction) {
        switch action {
        case .close: dismiss()
        case .reload:
            Task {
                await editor.reloadDiscardingChanges()
                sourceIsFocused = editor.original != nil
            }
        }
    }
}
