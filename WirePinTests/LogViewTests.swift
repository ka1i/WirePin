import AppKit
import SwiftUI
import XCTest
import WirePinCore
@testable import WirePin

final class LogViewTests: XCTestCase {
    @MainActor
    func testLogStatesFitTheMinimumContentAreaInBothAppearances() async throws {
        let output = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("build/log-page-refinement/screenshots", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (scheme, name) in [(ColorScheme.light, "light"), (.dark, "dark")] {
            for state in ["records", "empty", "unavailable", "cached"] {
                let domain = "WirePin.logs.appearance." + UUID().uuidString
                let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
                defer { defaults.removePersistentDomain(forName: domain) }
                let diagnostic = CommandDiagnostic(command: .up, outcome: .failed, exitStatus: 1, durationMilliseconds: 20,
                    standardError: String(repeating: "运行工具返回错误，请检查后重试。", count: 12))
                let entries = (0..<500).map { LogEntry(date: Date(timeIntervalSince1970: Double($0)), source: .helper,
                    event: .commandCompleted, diagnostic: $0 == 499 ? diagnostic : nil) }
                let model = LogModel(defaults: defaults) { _ in
                    if state == "unavailable" || state == "cached" { throw HelperClientError.transportFailure }
                    return state == "records" ? entries : []
                }
                if state == "cached" { model.record(.started) }
                await model.refresh()
                let host = NSHostingView(rootView: LogView(model: model, openSettings: {}).background(.background).environment(\.colorScheme, scheme))
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 540),
                    styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                window.contentView = host
                window.makeKeyAndOrderFront(nil)
                defer { window.close() }
                try await Task.sleep(for: .milliseconds(100))
                host.layoutSubtreeIfNeeded()
                XCTAssertLessThanOrEqual(host.fittingSize.width, 760, "\(name)-\(state)")
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try data.write(to: output.appendingPathComponent("\(name)-\(state).png"))
                let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
                attachment.name = "logs-\(name)-\(state)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }
}
