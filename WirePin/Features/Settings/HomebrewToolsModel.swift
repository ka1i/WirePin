import Foundation
import Observation

@MainActor @Observable
final class HomebrewToolsModel {
    enum State: Equatable {
        case unchecked, checking
        case observed(HomebrewWireGuardTools.Observation)
    }

    private(set) var state: State = .unchecked
    @ObservationIgnored private let inspect: @Sendable () async -> HomebrewWireGuardTools.Inspection
    @ObservationIgnored private var inspection: (id: UUID, task: Task<HomebrewWireGuardTools.Inspection, Never>)?

    init(inspect: @escaping @Sendable () async -> HomebrewWireGuardTools.Inspection = { await HomebrewWireGuardTools.inspect() }) {
        self.inspect = inspect
    }

    var isChecking: Bool { state == .checking }
    var needsInstallationGuidance: Bool {
        switch state {
        case .observed(.notDetected), .observed(.incomplete): true
        default: false
        }
    }

    func refresh() async {
        let work: (id: UUID, task: Task<HomebrewWireGuardTools.Inspection, Never>)
        if let inspection { work = inspection }
        else {
            let inspect = self.inspect
            work = (UUID(), Task { await inspect() })
            inspection = work
            state = .checking
        }
        let observation = await work.task.value
        guard inspection?.id == work.id else { return }
        state = .observed(observation.summary)
        inspection = nil
    }

    var description: String {
        switch state {
        case .unchecked: "尚未检测 Homebrew 工具。"
        case .checking: "正在检测 Homebrew 工具文件…"
        case .observed(.notDetected): "未在 Homebrew 标准目录中找到所需工具。可先安装，再重新检测。"
        case .observed(.incomplete(let prefix, let tools)):
            "\(prefix) 中以下工具缺失或不符合要求：\(tools.joined(separator: "、"))。需要 Homebrew 可执行文件及 Bash 4 或更高版本。"
        case .observed(.mismatchedWireGuardTools(let prefix)):
            "\(prefix) 中的 wg 和 wg-quick 指向不同版本。请将两个工具链接到同一版 wireguard-tools，再重新检测。"
        case .observed(.detected(_, let version)):
            "已检测到 Homebrew 提供的 WireGuard 运行环境，版本 v\(version)。"
        case .observed(.unreadable): "无法读取 Homebrew 工具文件信息，安装状态尚未确认。"
        }
    }
}
