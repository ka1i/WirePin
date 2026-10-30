import SwiftUI

struct AboutView: View {
    @State private var showingLicense = false

    private static let applicationDescription = "用于在菜单栏管理本机 WireGuard 接口，快速查看状态并控制连接。WirePin 是独立开发项目，与 WireGuard 项目无隶属、认可或官方客户端关系。"
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版本"
    private let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
    private static let revisionLabel: String = {
        guard let url = Bundle.main.url(forResource: "GitRevision", withExtension: "txt"),
              let revision = try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
              !revision.isEmpty else { return "开发构建" }
        return revision
    }()

    private let systemRequirement = (Bundle.main.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String)
        .map { "macOS \($0) 或更高版本" } ?? "macOS"

    var body: some View {
        PageScrollView {
            identity

            GroupBox("系统要求") {
                AboutInfoRow {
                    Text("操作系统")
                        .fontWeight(.medium)
                        .foregroundStyle(.primary.opacity(0.72))
                } value: {
                    Text(systemRequirement)
                        .textSelection(.enabled)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("操作系统，\(systemRequirement)")
            }

            VStack(alignment: .leading, spacing: 8) {
                GroupBox("许可证") {
                    Button {
                        showingLicense = true
                    } label: {
                        AboutInfoRow {
                            Label("WirePin · 许可证", systemImage: "scroll")
                                .foregroundStyle(.tint)
                        } value: {
                            Text("AGPLv3")
                                .foregroundStyle(.primary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("WirePin · AGPLv3 许可证")
                    .accessibilityHint("在 WirePin 中打开")
                }

                Text("WirePin、隧舟名称及自有品牌素材（包括图标及其衍生图）不在 AGPLv3 授权范围内，另有明确声明的除外。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .sheet(isPresented: $showingLicense) {
            LicenseDocumentView()
        }
    }

    private var identity: some View {
        HStack(alignment: .center, spacing: 16) {
            Image("WirePinLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 68, height: 68)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text("隧舟 WirePin")
                    .font(.title2.weight(.semibold))
                Text("macOS WireGuard 客户端 · 版本 \(version)+\(build) · \(Self.revisionLabel)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Text(Self.applicationDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("workspace.about.description")
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("隧舟 WirePin，版本 \(version)，构建 \(build)，提交 \(Self.revisionLabel)。\(Self.applicationDescription)")
    }
}

private struct LicenseDocumentView: View {
    @Environment(\.dismiss) private var dismiss

    private var contents: String {
        guard let url = Bundle.main.url(forResource: "LICENSE", withExtension: nil),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return "无法读取许可证文件。请重新安装 WirePin 后再试。"
        }
        return text
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("WirePin · AGPLv3 许可证")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button { dismiss() } label: {
                    Label("关闭", systemImage: "xmark")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.primary)
                .keyboardShortcut(.cancelAction)
                .help("关闭")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)

            Divider()

            ScrollView {
                Text(verbatim: contents)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 20)
            }
        }
        .frame(width: 564)
        .frame(minHeight: 460)
    }
}

private struct AboutInfoRow<Title: View, Value: View>: View {
    @ViewBuilder var title: () -> Title
    @ViewBuilder var value: () -> Value

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 20) {
            title()
            Spacer(minLength: 16)
            value()
                .fontWeight(.regular)
                .multilineTextAlignment(.trailing)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 2)
        .frame(minHeight: 30)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
