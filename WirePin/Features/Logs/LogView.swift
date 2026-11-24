import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WirePinCore

struct LogView: View {
    var model: LogModel = .shared
    let openSettings: () -> Void
    @State private var confirmingClear = false
    @State private var exporting = false
    @State private var exportDocument: LogExportDocument?
    @State private var notice: LogNotice?
    @State private var dismissedFailureID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 16).padding(.top, 16)
            if !model.entries.isEmpty {
                LogTextView(entries: model.entries)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                emptyContent.padding(.horizontal, 16)
                    .padding(.bottom, 16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .bottomTrailing) {
            if let notice = visibleNotice {
                LogNoticeView(notice: notice, openSettings: openSettings) {
                    if self.notice?.id == notice.id { self.notice = nil }
                    if model.failure?.id == notice.id { dismissedFailureID = notice.id }
                }
                    .padding(16)
            }
        }
        .task { await model.refresh() }
        .onChange(of: model.refreshGeneration) {
            guard !model.entries.isEmpty else { notice = nil; return }
            if model.failure != nil {
                notice = nil
            } else {
                notice = .init(kind: .information, title: "已刷新 \(model.lineCount) 行日志")
            }
        }
        .onChange(of: model.failure?.id) {
            if model.failure != nil { notice = nil }
        }
        .fileExporter(isPresented: $exporting, document: exportDocument, contentType: .plainText, defaultFilename: "wirepin-log") { result in
            exportDocument = nil
            switch result {
            case .success: notice = .init(kind: .success, title: "日志已导出", message: "导出内容为脱敏日志。")
            case .failure(let error):
                if (error as NSError).code != CocoaError.userCancelled.rawValue || (error as NSError).domain != NSCocoaErrorDomain {
                    notice = .init(kind: .error, title: "导出失败", message: "请重试，或选中日志文本复制。")
                }
            }
        }
        .confirmationDialog("清空全部日志？", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("全部清空", role: .destructive) {
                Task {
                    notice = nil
                    switch await model.clear() {
                    case .cleared: notice = .init(kind: .success, title: "全部日志已清空")
                    case .unconfirmed: break
                    case .busy: break
                    }
                }
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("将同时清空 WirePin、Helper 和 WireGuard 日志，此操作无法撤销。")
        }
    }

    private var visibleNotice: LogNotice? {
        if let notice { return notice }
        guard model.operation != .clear,
              let failure = model.failure, failure.issue == .clearUnconfirmed,
              failure.id != dismissedFailureID else { return nil }
        return LogNotice(id: failure.id, kind: failure.tone == .error ? .error : .warning,
            title: model.clearFailureTitle, message: model.message, action: .openSettings)
    }

    private var header: some View {
        HStack(spacing: 14) {
            Label {
                Text("\(model.lineCount) 行").accessibilityIdentifier("workspace.logs.heading")
            } icon: { Image(systemName: "text.alignleft") }
            Spacer(minLength: 0)
            Label("已脱敏", systemImage: "checkmark.shield")
            ControlGroup {
                Button(action: copy) { Label("复制全部", systemImage: "doc.on.doc") }
                    .disabled(model.entries.isEmpty).accessibilityIdentifier("workspace.logs.copy")
                    .help("复制全部日志")
                Button {
                    exportDocument = LogExportDocument(text: model.text)
                    exporting = true
                } label: { Label("导出", systemImage: "square.and.arrow.up") }
                .disabled(model.entries.isEmpty).accessibilityIdentifier("workspace.logs.export")
                .help("导出日志")
                Button("清空日志", systemImage: "trash", role: .destructive) { confirmingClear = true }
                    .disabled(model.entries.isEmpty || model.busy).accessibilityIdentifier("workspace.logs.clear")
                    .help("清空全部日志").accessibilityLabel("清空全部日志")
            }
            .labelStyle(.iconOnly)
            .fixedSize()
        }
        .font(.caption)
    }

    @ViewBuilder
    private var emptyContent: some View {
        if model.availability == .pending || model.operation != nil {
            VStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(model.operation == .clear ? "正在清空日志…" : "正在载入日志…")
                    .foregroundStyle(.secondary)
            }
            .accessibilityIdentifier("workspace.logs.loading")
        } else {
            ContentUnavailableView("暂无日志", systemImage: "doc.text.magnifyingglass",
                description: Text("可点击右上角刷新，查看最新日志。"))
                .accessibilityIdentifier("workspace.logs.empty")
        }
    }

    private func copy() {
        let snapshot = model.text
        let board = NSPasteboard.general
        board.clearContents()
        notice = board.setString(snapshot, forType: .string)
            ? .init(kind: .success, title: "已复制全部日志", message: "已复制当前显示的脱敏日志。")
            : .init(kind: .error, title: "未能复制", message: "可选中文本后按 ⌘C，或使用“导出”。")
    }
}

private struct LogExportDocument: FileDocument {
    static let readableContentTypes = [UTType.plainText]
    let text: String

    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents, let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.text = text
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
