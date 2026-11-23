import AppKit
import SwiftUI
import Synchronization
import XCTest
import WirePinCore
@testable import WirePin

final class ConfigurationSourceEditorTests: XCTestCase {
    @MainActor func testOpeningEditorLoadsSourceWithoutASeparateAction() async throws {
        let source = Data("[Interface]\nPrivateKey = dwdtCnMYpX08FsFyUbJmRd9ML4frwJkqsXf7pR25LCo=\n[Peer]\nPublicKey = AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=\n".utf8)
        let configuration = try StoredConfiguration(interfaceName: InterfaceName("wg0"), source: source)
        let reads = Mutex(0)
        let model = ConfigurationWorkspaceModel(
            readFile: { _ in throw CocoaError(.fileReadUnknown) },
            list: { ConfigurationList(configurations: [configuration]) },
            importConfiguration: { _, _, _ in throw CocoaError(.fileWriteUnknown) },
            readSource: { name in
                reads.withLock { $0 += 1 }
                return try ConfigurationSource(interfaceName: name, source: source)
            }
        )
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 540),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: ConfigurationSourceEditor(configuration: configuration.reference, model: model))
        window.contentView = host

        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while ContinuousClock.now < deadline {
            host.layoutSubtreeIfNeeded()
            if let textView = sourceTextView(in: host), textView.string == String(decoding: source, as: UTF8.self) {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(reads.withLock { $0 }, 1, "Opening the editor should read the source exactly once.")
        XCTAssertEqual(sourceTextView(in: host)?.string, String(decoding: source, as: UTF8.self))
        XCTAssertEqual(sourceTextView(in: host)?.isEditable, true)
    }

    @MainActor func testEditorStatesFitTheMinimumSizeInBothAppearances() async throws {
        let output = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("build/editor-page-review/screenshots", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let source = Data("""
        [Interface]
        PrivateKey = dwdtCnMYpX08FsFyUbJmRd9ML4frwJkqsXf7pR25LCo=
        Address = 10.0.0.2/24
        DNS = 1.1.1.1

        [Peer]
        PublicKey = AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=
        Endpoint = gateway.example.com:51820
        AllowedIPs = 0.0.0.0/0, ::/0
        PersistentKeepalive = 25
        """.utf8)
        for (scheme, label) in [(ColorScheme.light, "light"), (.dark, "dark")] {
            for scenario in ["ready", "long-name", "unavailable"] {
                let configuration = try StoredConfiguration(interfaceName: InterfaceName("wg0"),
                    displayName: ConfigurationDisplayName(scenario == "long-name" ? String(repeating: "办公室与开发环境", count: 9) : "办公室"),
                    source: source)
                let reads = Mutex(0)
                let model = ConfigurationWorkspaceModel(
                    readFile: { _ in throw CocoaError(.fileReadUnknown) },
                    list: { ConfigurationList(configurations: [configuration]) },
                    importConfiguration: { _, _, _ in throw CocoaError(.fileWriteUnknown) },
                    readSource: { name in
                        reads.withLock { $0 += 1 }
                        if scenario == "unavailable" { throw HelperClientError.transportFailure }
                        return try ConfigurationSource(interfaceName: name, source: source)
                    }
                )
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 440),
                                      styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                defer { window.close() }
                let host = NSHostingView(rootView: ConfigurationSourceEditor(configuration: configuration.reference, model: model)
                    .background(.background).environment(\.colorScheme, scheme))
                window.contentView = host
                for _ in 0..<20 {
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(10))
                }
                XCTAssertEqual(reads.withLock { $0 }, 1)
                XCTAssertEqual(host.bounds.size, NSSize(width: 560, height: 440), "\(label)-\(scenario)")
                XCTAssertEqual(sourceTextView(in: host) == nil, scenario == "unavailable")
                if let scrollView = sourceTextView(in: host)?.enclosingScrollView {
                    XCTAssertTrue(host.bounds.contains(host.convert(scrollView.bounds, from: scrollView)))
                }
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try data.write(to: output.appendingPathComponent("\(label)-\(scenario).png"))
                let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
                attachment.name = "editor-\(label)-\(scenario)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    @MainActor private func sourceTextView(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView { return textView }
        return view.subviews.lazy.compactMap { self.sourceTextView(in: $0) }.first
    }

}
