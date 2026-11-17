import SwiftUI
import WirePinCore

struct ConfigurationDetailView: View {
    let configuration: StoredConfiguration
    let model: ApplicationModel
    @State private var copiedPublicKey = false

    var body: some View {
        PageScrollView {
            ConfigurationHeader(
                name: configuration.displayName.value,
                status: model.state(for: configuration.interfaceName).title,
                symbol: statusSymbol, tone: model.statusTone(for: configuration.interfaceName),
                actionTitle: model.actionTitle(configuration.interfaceName), canOperate: model.canOperate(configuration.interfaceName)
            ) { Task { await model.toggle(configuration.interfaceName) } }
            ConfigurationGroup(title: "接口") {
                ConfigurationField("接口") { mono(configuration.interfaceName.value) }
                ConfigurationField("公钥", hint: "本机接口的公钥，供远端配置节点时使用。") {
                    HStack(alignment: .top, spacing: 8) {
                        mono(configuration.publicKey).textSelection(.enabled)
                        Button {
                            NSPasteboard.general.clearContents()
                            copiedPublicKey = NSPasteboard.general.setString(configuration.publicKey, forType: .string)
                        } label: { Image(systemName: copiedPublicKey ? "checkmark" : "doc.on.doc") }
                        .buttonStyle(.borderless)
                        .help(copiedPublicKey ? "接口公钥已复制" : "复制接口公钥")
                        .accessibilityLabel(copiedPublicKey ? "接口公钥已复制" : "复制接口公钥")
                    }
                }
                ConfigurationField("接口地址") { mono(values(configuration.addressPreview)) }
                if configuration.addressCount > configuration.addressPreview.count {
                    ConfigurationField("其他地址") {
                        Text("其余 \(configuration.addressCount - configuration.addressPreview.count) 个地址保存在配置文件中。")
                    }
                }
                ConfigurationField("节点数") { Text(String(configuration.peerCount)) }
            }
        }
        .onChange(of: configuration.publicKey) { _, _ in copiedPublicKey = false }
        .accessibilityIdentifier("workspace.configuration.detail")
    }

    private var statusSymbol: String {
        switch model.state(for: configuration.interfaceName) {
        case .active: "checkmark.circle.fill"
        case .failed: "exclamationmark.circle"
        case .unknown: "questionmark.circle"
        case .connecting, .disconnecting, .switching: "circle.dotted"
        case .inactive: "circle"
        }
    }
}

struct ConfigurationHeader: View {
    let name: String
    let status: String
    let symbol: String
    let tone: StatusTone
    let actionTitle: String
    let canOperate: Bool
    let action: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(name).font(.title2.weight(.semibold)).lineLimit(1).layoutPriority(1)
            Label(status, systemImage: symbol)
                .font(.system(size: 12, weight: .medium)).foregroundStyle(tone.color)
                .fixedSize()
            Button(actionTitle, action: action)
                .buttonStyle(.borderedProminent).controlSize(.regular)
                .frame(minWidth: 90).disabled(!canOperate)
                .accessibilityIdentifier("configuration.connection.toggle")
            Spacer(minLength: 0)
        }
        .padding(.bottom, 2)
    }
}

private struct ConfigurationGroup<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        GroupBox {
            Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 7, content: content)
        } label: {
            Text(title).font(.headline)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

private struct ConfigurationField<Content: View>: View {
    let title: String
    var hint: String? = nil
    @ViewBuilder var content: () -> Content

    init(_ title: String, hint: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title; self.hint = hint; self.content = content
    }

    var body: some View {
        GridRow(alignment: .top) {
            Text(title).foregroundStyle(.secondary).fixedSize()
                .accessibilityHint(hint ?? "")
            content().font(.body).frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

private func mono(_ value: String) -> some View {
    Text(value).font(.callout.monospaced()).fixedSize(horizontal: false, vertical: true)
}
private func values(_ entries: [String]) -> String { entries.isEmpty ? "未设置" : entries.joined(separator: "\n") }
