import Foundation
import WirePinCore

struct HelperDiagnosticContent {
    struct Section: Identifiable {
        let title: String
        let content: String
        var id: String { title }
    }

    let sections: [Section]

    var text: String {
        sections.map { "## \($0.title)\n\($0.content)" }.joined(separator: "\n\n")
    }

    @MainActor
    init(report: HelperDiagnosticReport, health: HelperHealthModel) {
        let installation: String = switch report.installation {
        case .absent: "未安装"
        case .installed: "安装文件完整"
        case .needsRepair: "安装不完整或版本不匹配，需要修复"
        case .unknown: "未知"
        }
        let registration: String = switch report.registration {
        case .absent: "未注册"
        case .registered: "已注册"
        case .unknown: "未知"
        }
        let running: String = switch health.displayState {
        case .responding: "已响应"
        case .failed: report.registration == .absent ? "未运行" : "无法确认"
        case .unchecked, .checking: "尚未确认"
        }
        let identity = report.identityMatches.map { $0 ? "与当前 App 匹配" : "不匹配" } ?? "尚未确认"
        let events = report.events.map { event in
            switch event {
            case .started: "服务启动"
            case .startupRejected: "服务启动校验未通过"
            case .installed: "首次安装完成"
            case .repaired: "安装或修复完成"
            case .restarted: "服务重启完成"
            case .uninstalled: "服务卸载完成"
            case .failed: "维护未完成"
            }
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版本"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        let revision = Bundle.main.url(forResource: "GitRevision", withExtension: "txt")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) }
        let runtime = report.runtimeVersions
        let systemVersion = ProcessInfo.processInfo.operatingSystemVersionString
            .replacingOccurrences(of: "Version ", with: "", options: .anchored)
            .replacingOccurrences(of: "(Build ", with: "(")

        sections = [
            Section(title: "系统", content: "macOS：\(systemVersion)"),
            Section(title: "WirePin", content: "版本：\(version)+\(build) · \(revision.flatMap { $0.isEmpty ? nil : $0 } ?? "尚未确认")"),
            Section(title: "可信后端助手", content: """
                安装：\(installation)
                服务注册：\(registration)
                运行：\(running)
                身份：\(identity)
                助手版本：\(report.installedRevision ?? "尚未确认")
                健康检查：\(health.description)
                """),
            Section(title: "WireGuard Tools", content: """
                wg：\(runtime?.wireGuardTools ?? "尚未确认")
                wg-quick：\(runtime?.wireGuardTools ?? "尚未确认")
                wireguard-go：\(runtime?.wireguardGo ?? "尚未确认")
                """),
            Section(title: "活动接口", content: report.runningInterfaces.map {
                $0.isEmpty ? "无" : $0.map(\.value).joined(separator: "、")
            } ?? "尚未确认"),
            Section(title: "最近服务事件", content: events.isEmpty ? "暂无可用事件" : events.joined(separator: "\n")),
            Section(title: "最近运行命令", content: report.commands.isEmpty ? "暂无可用记录" : report.commands.map(\.line).joined(separator: "\n"))
        ]
    }
}
