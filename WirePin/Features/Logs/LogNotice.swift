import SwiftUI

struct LogNotice: Identifiable {
    enum Kind { case success, information, warning, error }
    enum Action { case openSettings }
    let id: UUID
    let kind: Kind
    let title: String
    var message: String? = nil
    var action: Action? = nil

    init(id: UUID = UUID(), kind: Kind, title: String, message: String? = nil, action: Action? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.message = message
        self.action = action
    }

    var dismissDelay: Duration? {
        switch kind {
        case .success: .seconds(3)
        case .information: .seconds(5)
        case .warning, .error: nil
        }
    }
}

struct LogNoticeView: View {
    let notice: LogNotice
    let openSettings: () -> Void
    let dismiss: () -> Void
    @State private var hovering = false
    @AccessibilityFocusState private var accessibilityFocused: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private var hasDetail: Bool { notice.message?.isEmpty == false }

    var body: some View {
        HStack(alignment: hasDetail ? .top : .center, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(notice.title).font(.callout.weight(.semibold))
                if let message = notice.message, !message.isEmpty {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: hasDetail ? .infinity : nil, alignment: .leading)
            if notice.action == .openSettings {
                Button("打开设置", action: openSettings)
                    .buttonStyle(.bordered).controlSize(.small)
                    .accessibilityIdentifier("workspace.logs.openSettings")
            }
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .help("关闭通知").accessibilityLabel("关闭通知")
        }
        .padding(11)
        .frame(width: hasDetail ? 320 : nil, alignment: .leading)
        .fixedSize(horizontal: !hasDetail, vertical: true)
        .background {
            if reduceTransparency {
                RoundedRectangle(cornerRadius: 12).fill(.background)
            } else {
                Color.clear.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(.primary.opacity(0.12)).allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.1), radius: 9, y: 3)
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onTapGesture { }
        .onHover { hovering = $0 }
        .task(id: notice.id) {
            guard var remaining = notice.dismissDelay else { return }
            let interval = Duration.milliseconds(100)
            while remaining > .zero {
                do { try await Task.sleep(for: interval) } catch { return }
                guard !Task.isCancelled else { return }
                if !hovering { remaining -= interval }
            }
            dismiss()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel([notice.title, notice.message].compactMap { $0 }.joined(separator: "。"))
        .accessibilityFocused($accessibilityFocused)
        .task(id: notice.id) { accessibilityFocused = notice.kind == .warning || notice.kind == .error }
        .accessibilityIdentifier("workspace.logs.feedback")
    }

    private var symbol: String {
        switch notice.kind {
        case .success: "checkmark.circle.fill"
        case .information: "info.circle.fill"
        case .warning, .error: "exclamationmark.triangle.fill"
        }
    }

    private var tint: Color {
        switch notice.kind {
        case .success: StatusTone.success.color
        case .information: .accentColor
        case .warning: StatusTone.warning.color
        case .error: StatusTone.error.color
        }
    }
}
