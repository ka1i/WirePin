import SwiftUI
import WirePinCore

struct ConfigurationDetailView: View {
    let configuration: StoredConfiguration
    let model: ApplicationModel
    let refreshGeneration: UInt64
    @State private var copiedPublicKey = false
    @State private var detailModel: ConfigurationDetailModel

    init(configuration: StoredConfiguration, model: ApplicationModel, refreshGeneration: UInt64) {
        self.configuration = configuration
        self.model = model
        self.refreshGeneration = refreshGeneration
        _detailModel = State(initialValue: ConfigurationDetailModel { name in try await model.configurations.details(name) })
    }

    private var request: ConfigurationDetailRequest {
        ConfigurationDetailRequest(interfaceName: configuration.interfaceName, revision: configuration.revision, refreshGeneration: refreshGeneration)
    }

    private var state: TunnelState { model.state(for: configuration.interfaceName) }
    private var active: ActiveTunnel? {
        model.tunnel.active.flatMap { $0.name == configuration.interfaceName ? $0 : nil }
    }
    private var sample: TunnelStatistics? {
        guard active != nil else { return nil }
        return model.statistics.flatMap { $0.name == configuration.interfaceName ? $0 : nil }
    }

    var body: some View {
        PageScrollView {
            ConfigurationHeader(
                name: detailModel.snapshot?.configuration.displayName.value ?? configuration.displayName.value,
                status: state.title, symbol: statusSymbol, tone: model.statusTone(for: configuration.interfaceName),
                actionTitle: model.actionTitle(configuration.interfaceName), canOperate: model.canOperate(configuration.interfaceName)
            ) {
                Task { await model.toggle(configuration.interfaceName) }
            }
            ConfigurationRuntimeSummary(configuration: configuration, model: model)
            statusMessages
            ConfigurationGroup(title: "接口") {
                ConfigurationField("接口") { mono(configuration.interfaceName.value) }
                if let details = detailModel.snapshot {
                    ConfigurationField("公钥", hint: "本机接口的公钥，供远端配置节点时使用。") {
                        HStack(alignment: .top, spacing: 8) {
                            mono(details.configuration.publicKey).textSelection(.enabled)
                            Button {
                                NSPasteboard.general.clearContents()
                                copiedPublicKey = NSPasteboard.general.setString(details.configuration.publicKey, forType: .string)
                            } label: { Image(systemName: copiedPublicKey ? "checkmark" : "doc.on.doc") }
                            .buttonStyle(.borderless)
                            .help(copiedPublicKey ? "接口公钥已复制" : "复制接口公钥")
                            .accessibilityLabel(copiedPublicKey ? "接口公钥已复制" : "复制接口公钥")
                        }
                    }
                    ConfigurationField("接口地址") { mono(values(details.addresses)) }
                    ConfigurationField("DNS") { mono(values(details.dns)) }
                }
                ConfigurationField("监听端口", hint: "本机接口使用的 UDP 端口。连接后显示实际监听端口。") {
                    let port = ConfigurationListenPortPresentation(configuration: detailModel.snapshot, observed: sample?.listenPort, active: active != nil)
                    VStack(alignment: .leading, spacing: 1) {
                        mono(port.value)
                        if let configured = port.configuredValue {
                            Text("配置：\(configured)").font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                }
                if let mtu = detailModel.snapshot?.mtu { ConfigurationField("MTU") { mono(String(mtu)) } }
                if let active, !active.device.isEmpty { ConfigurationField("设备") { mono(active.device) } }
                // The running peer set may still belong to an older configuration.
                // Keep its total visible when the current node rows cannot represent it.
                if let sample, sample.peers.count > 1 ||
                    Set(detailModel.snapshot?.peers.map(\.publicKey) ?? []) != Set(sample.peers.map(\.publicKey)) {
                    ConfigurationField("传输合计") {
                        HStack(spacing: 16) {
                            Text("发送 \(bytes(sample.transmittedBytes))")
                            Text("接收 \(bytes(sample.receivedBytes))")
                        }
                        .monospacedDigit()
                    }
                }
            }
            if let details = detailModel.snapshot {
                ForEach(Array(details.peers.enumerated()), id: \.element.publicKey) { index, peer in
                    ConfigurationPeerView(index: index + 1, peer: peer, active: active != nil, sample: sample)
                }
            } else if let feedback = detailModel.feedback {
                Label(feedback.text, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(feedback.tone.color)
            } else {
                ProgressView("正在读取配置详情…")
            }
        }
        .onChange(of: detailModel.snapshot?.configuration.publicKey) { _, _ in copiedPublicKey = false }
        .task(id: request) { await detailModel.load(request) }
        .accessibilityIdentifier("workspace.configuration.detail")
    }

    @ViewBuilder private var statusMessages: some View {
        if helperUnavailable {
            Label {
                Text(model.helper.health.serviceStatus.headline + "。" + model.helper.health.serviceStatus.detail)
            } icon: { Image(systemName: "exclamationmark.triangle") }
            .font(.callout).foregroundStyle(model.helper.health.statusTone.color)
        } else if let feedback = model.feedback {
            Label(feedback.text, systemImage: "exclamationmark.circle")
                .font(.callout).foregroundStyle(feedback.tone.color)
        }
        if let feedback = model.configurations.listFeedback {
            Label("接口列表未更新。" + feedback.text, systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(feedback.tone.color)
        }
        if let active, active.revision != (detailModel.snapshot?.configuration.revision ?? configuration.revision) {
            Label("配置已修改，当前连接仍使用原配置。下次连接时生效。", systemImage: "arrow.triangle.2.circlepath")
                .font(.callout).foregroundStyle(StatusTone.warning.color)
        }
        if let progress {
            Label(progress, systemImage: "clock.arrow.circlepath")
                .font(.caption).foregroundStyle(StatusTone.information.color)
        }
    }

    private var helperUnavailable: Bool {
        switch model.helper.health.displayState {
        case .failed: true
        case .unchecked, .checking, .responding: false
        }
    }
    private var progress: String? {
        switch state {
        case .connecting: "正在连接接口，等待助手确认…"
        case .switching: "先断开当前接口，再连接此配置…"
        case .disconnecting: "正在断开接口，等待助手确认…"
        default: nil
        }
    }
    private var statusSymbol: String {
        switch state {
        case .active: "checkmark.circle.fill"
        case .failed: "exclamationmark.circle"
        case .unknown: "questionmark.circle"
        case .connecting, .disconnecting, .switching: "circle.dotted"
        case .inactive: "circle"
        }
    }
}

struct ConfigurationListenPortPresentation {
    let value: String
    let configuredValue: String?

    init(configuration: ConfigurationDetails?, observed: UInt16?, active: Bool) {
        let configured = configuration?.listenPort.flatMap { $0 == 0 ? nil : $0 }
        if active {
            value = observed.map { $0 == 0 ? "尚未分配" : String($0) } ?? "尚未确认"
            configuredValue = configured.flatMap { $0 == observed ? nil : String($0) }
        } else {
            value = configuration == nil ? "尚未确认" : configured.map(String.init) ?? "自动分配"
            configuredValue = nil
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

private struct ConfigurationRuntimeSummary: View {
    let configuration: StoredConfiguration
    let model: ApplicationModel
    private var active: ActiveTunnel? {
        model.tunnel.active.flatMap { $0.name == configuration.interfaceName ? $0 : nil }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let state = model.state(for: configuration.interfaceName)
            let sample = active.flatMap { _ in model.statistics.flatMap { $0.name == configuration.interfaceName ? $0 : nil } }
            let stale = sample.map { model.statisticsUnavailable || state == .unknown || context.date.timeIntervalSince($0.sampledAt) > 10 } ?? false
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    ConfigurationMetric(title: "本次连接", value: sessionClock(at: context.date, state: state))
                    ConfigurationMetric(title: "累计连接", value: totalClock(at: context.date, state: state))
                    ConfigurationMetric(title: "当前速率", value: rateText(sample: sample, stale: stale))
                }
                if stale, let sample {
                    Label("数据未更新。显示 \(sample.sampledAt.formatted(date: .omitted, time: .standard)) 的记录。", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(StatusTone.warning.color)
                } else if active != nil, sample == nil {
                    Text("等待流量采样…").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func sessionClock(at now: Date, state: TunnelState) -> String {
        guard state != .unknown else { return "尚未确认" }
        guard let active else { return duration(0) }
        return duration(now.timeIntervalSince(active.startedAt))
    }
    private func totalClock(at now: Date, state: TunnelState) -> String {
        guard state != .unknown else { return "尚未确认" }
        let elapsed = active.map { max(0, now.timeIntervalSince($0.startedAt)) } ?? 0
        return duration(model.tunnel.accumulatedSeconds[configuration.id, default: 0] + elapsed)
    }
    private func rateText(sample: TunnelStatistics?, stale: Bool) -> String {
        guard sample != nil, !stale, let rates = model.rates else { return "↓ 无数据  ↑ 无数据" }
        return "↓ \(rate(rates.received))  ↑ \(rate(rates.transmitted))"
    }
}

private struct ConfigurationMetric: View {
    let title: String
    let value: String

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 7) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.body.weight(.medium)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

private struct ConfigurationPeerView: View {
    let index: Int
    let peer: ConfigurationDetails.Peer
    let active: Bool
    let sample: TunnelStatistics?

    private var observed: TunnelStatistics.Peer? { sample?.peers.first { $0.publicKey == peer.publicKey } }
    private var endpoint: String { active ? observed?.endpoint ?? "无数据" : peer.endpoint ?? "未设置" }

    var body: some View {
        ConfigurationGroup(title: "节点 \(index)") {
            ConfigurationField("公钥") { mono(peer.publicKey).textSelection(.enabled) }
            ConfigurationField("端点", hint: "Endpoint：节点的通信地址与端口。") {
                VStack(alignment: .leading, spacing: 1) {
                    mono(endpoint)
                    if active, let configured = peer.endpoint, configured != endpoint {
                        Text("配置：\(configured)").font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }
            }
            ConfigurationField("允许地址", hint: "AllowedIPs：配置中指定的发送目标与接收源地址范围，不等于系统完整路由表。") {
                mono(values(peer.allowedIPs))
            }
            if let seconds = peer.persistentKeepalive {
                ConfigurationField("保活间隔") { Text("\(seconds) 秒") }
            }
            ConfigurationField("累计接收") { Text(bytes(observed?.receivedBytes)).monospacedDigit() }
            ConfigurationField("累计发送") { Text(bytes(observed?.transmittedBytes)).monospacedDigit() }
            ConfigurationField("最近握手") {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(handshake(at: context.date))
                }
            }
        }
    }

    private func handshake(at now: Date) -> String {
        guard let observed else { return "无数据" }
        guard let date = observed.lastHandshake else { return "尚无握手记录" }
        let seconds = Int(now.timeIntervalSince(date))
        if seconds < 0 { return "时间异常" }
        if seconds < 60 { return "\(seconds) 秒前" }
        if seconds < 3_600 { return "\(seconds / 60) 分 \(seconds % 60) 秒前" }
        return "\(seconds / 3_600) 小时前"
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
private func bytes(_ value: UInt64?) -> String {
    guard let value else { return "无数据" }
    if value < 1_024 { return "\(value) B" }
    let (amount, unit) = byteMagnitude(Double(value))
    return String(format: "%.2f %@", locale: Locale(identifier: "en_US_POSIX"), amount, unit)
}
private func rate(_ value: Double?) -> String {
    guard let value, value.isFinite, value >= 0 else { return "无数据" }
    if value == 0 { return "0 B/s" }
    let (amount, unit) = byteMagnitude(value)
    let pattern = unit == "B" && amount >= 10 ? "%.0f %@/s" : "%.2f %@/s"
    return String(format: pattern, locale: Locale(identifier: "en_US_POSIX"), amount, unit)
}
private func byteMagnitude(_ value: Double) -> (Double, String) {
    var amount = value
    let units = ["B", "KiB", "MiB", "GiB", "TiB"]
    for unit in units.dropLast() {
        if amount < 1_024 { return (amount, unit) }
        amount /= 1_024
    }
    return (amount, "TiB")
}
private func duration(_ seconds: TimeInterval) -> String {
    let value = Int(max(0, seconds))
    return String(format: "%02d:%02d:%02d", value / 3_600, (value / 60) % 60, value % 60)
}
