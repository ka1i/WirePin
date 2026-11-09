import AppKit
import SwiftUI

struct HelperDiagnosticsSheet: View {
    let report: HelperDiagnosticContent
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var copyFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("诊断报告").font(.headline)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(report.text, forType: .string)
                    copyFailed = !copied
                } label: {
                    Label(copied ? "已复制" : "复制报告", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .help(copied ? "已复制" : "复制报告")
                .accessibilityIdentifier("settings.helper.diagnostics.copy")
                Button { dismiss() } label: {
                    Label("关闭", systemImage: "xmark")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .keyboardShortcut(.cancelAction)
                .help("关闭")
                .accessibilityIdentifier("settings.helper.diagnostics.close")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(.primary)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(report.sections.enumerated()), id: \.element.id) { index, section in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(section.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(verbatim: section.content)
                                .font(.system(.caption2, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(section.title)。\(section.content)")

                        if index < report.sections.count - 1 {
                            Divider().padding(.vertical, 9)
                        }
                    }
                }
                .padding(20)
            }
        }
        .frame(width: 620, height: 460)
        .alert("复制报告失败", isPresented: $copyFailed) {
            Button("好", role: .cancel) {}
        }
    }
}
