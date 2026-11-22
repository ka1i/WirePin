import AppKit
import SwiftUI
import XCTest
import WirePinCore
@testable import WirePin

final class MenuBarAppearanceTests: XCTestCase {
    @MainActor
    func testStatusLabelColorsInBothAppearances() throws {
        let fixtures: [(TunnelState, StatusTone)] = [
            (.inactive, .neutral), (.connecting, .information), (.active, .success),
            (.disconnecting, .information), (.switching, .information), (.failed, .error),
            (.unknown, .neutral), (.unknown, .warning)
        ]
        for (scheme, appearance) in [(ColorScheme.light, "light"), (.dark, "dark")] {
            let content = VStack(alignment: .leading, spacing: 10) {
                ForEach(fixtures.indices, id: \.self) { index in
                    MenuBarStatusLabel(state: fixtures[index].0, tone: fixtures[index].1)
                }
            }
            .font(.system(size: 13))
            .padding(12)
            .background(scheme == .dark ? Color.black : Color.white)
            .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("build/menu-appearance", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appendingPathComponent("\(appearance)-status-colors.png"))
            let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
            attachment.name = "menu-status-colors-\(appearance)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    @MainActor
    func testCompactMenuStatesInBothAppearances() throws {
        let name = try InterfaceName("wg0")
        let fixtures: [(String, MenuBarPresentation, [MenuBarPanelContent.Row])] = [
            ("missing", presentation(.failed(.connectionInvalidated), installation: .missing), []),
            ("unreachable", presentation(.failed(.timedOut)), []),
            ("empty", presentation(.responding), []),
            ("active", presentation(.responding, count: 2), [
                .init(name: name, title: "办公室接口名称很长时仍可操作", state: .active, enabled: true, tone: .success),
                .init(name: try InterfaceName("wg1"), title: "家中", state: .inactive, enabled: true, tone: .neutral)
            ]),
            ("failed", presentation(.responding, count: 1, failure: "接口操作未完成，请在设置中重新检测可信后端助手。"), [
                .init(name: name, title: "办公室", state: .failed, enabled: true, tone: .error)
            ]),
            ("scrolling", presentation(.responding, count: 8), try (0..<8).map {
                .init(name: try InterfaceName("wg\($0)"), title: "接口 \($0 + 1)", state: .inactive, enabled: true, tone: .neutral)
            })
        ]
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("build/menu-appearance", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (scheme, appearance) in [(ColorScheme.light, "light"), (.dark, "dark")] {
            for (label, presentation, rows) in fixtures {
                let connected = label == "active"
                let content = MenuBarPanelContent(presentation: presentation,
                    summary: .init(state: connected ? .active : label == "failed" ? .failed : .inactive,
                        subject: connected ? "办公室接口名称很长时仍可操作" : nil,
                        activeName: connected ? name : nil, allowedAddresses: connected ? "10.0.0.0/8、192.168.0.0/16" : nil,
                        canDisconnect: connected), rows: rows, toggle: { _ in }, openWorkspace: {}, quit: {})
                    .environment(\.colorScheme, scheme)
                let host = NSHostingView(rootView: content)
                host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                let size = host.fittingSize
                XCTAssertEqual(size.width, 216, accuracy: 0.5, label)
                XCTAssertLessThan(size.height, 500, label)
                // ImageRenderer omits AppKit-backed scrolling content; verify its layout without a misleading snapshot.
                if label == "scrolling" { continue }
                let renderer = ImageRenderer(content: content)
                renderer.proposedSize = ProposedViewSize(size)
                renderer.scale = 2
                let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
                let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try data.write(to: directory.appendingPathComponent("\(appearance)-\(label).png"))
                let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
                attachment.name = "menu-\(appearance)-\(label)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    @MainActor
    private func presentation(_ health: HelperHealthModel.State, installation: HelperInstallationPresence = .present,
                              count: Int = 0, failure: String? = nil) -> MenuBarPresentation {
        MenuBarPresentation(helperStatus: .init(health: health, installation: installation), listState: .loaded,
                            configurationCount: count, feedback: failure.map { StatusMessage($0, tone: .error) })
    }
}
