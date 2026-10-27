import AppKit
import SwiftUI
import Testing
@testable import WirePin

@Suite(.serialized) @MainActor
struct WorkspaceWindowTests {
    @Test(arguments: [
        FrameCase(saved: nil, screens: [NSRect(x: 0, y: 0, width: 1_600, height: 1_000)], expected: NSRect(x: 288, y: 200, width: 1_024, height: 600)),
        FrameCase(saved: NSRect(x: 50, y: 80, width: 1_280, height: 800), screens: [NSRect(x: 0, y: 0, width: 1_600, height: 1_000)], expected: NSRect(x: 50, y: 80, width: 1_280, height: 800)),
        FrameCase(saved: NSRect(x: -1_500, y: 100, width: 1_280, height: 800), screens: [NSRect(x: -1_600, y: 0, width: 1_600, height: 1_000), NSRect(x: 0, y: 0, width: 1_600, height: 1_000)], expected: NSRect(x: -1_500, y: 100, width: 1_280, height: 800)),
        FrameCase(saved: NSRect(x: -1_500, y: 100, width: 1_280, height: 800), screens: [NSRect(x: 0, y: 0, width: 1_600, height: 1_000)], expected: NSRect(x: 0, y: 100, width: 1_280, height: 800)),
        FrameCase(saved: NSRect(x: 50, y: 80, width: 400, height: 300), screens: [NSRect(x: 0, y: 0, width: 1_600, height: 1_000)], expected: NSRect(x: 50, y: 80, width: 1_024, height: 600)),
        FrameCase(saved: NSRect(x: 0, y: 0, width: 2_000, height: 1_200), screens: [NSRect(x: 0, y: 0, width: 1_400, height: 900)], expected: NSRect(x: 0, y: 0, width: 1_400, height: 900)),
        FrameCase(saved: NSRect(x: CGFloat.nan, y: 0, width: 1_280, height: 800), screens: [NSRect(x: 0, y: 0, width: 1_600, height: 1_000)], expected: NSRect(x: 288, y: 200, width: 1_024, height: 600)),
        FrameCase(saved: NSRect(x: 40, y: 20, width: -1, height: 600), screens: [NSRect(x: 0, y: 0, width: 1_600, height: 1_000)], expected: NSRect(x: 288, y: 200, width: 1_024, height: 600)),
        FrameCase(saved: nil, screens: [NSRect(x: -800, y: 40, width: 800, height: 500)], expected: NSRect(x: -800, y: -60, width: 1_024, height: 600))
    ])
    func restoredFrameFitsTheAvailableScreen(test: FrameCase) {
        #expect(WorkspaceWindowMetrics.restoredFrame(test.saved, visibleFrames: test.screens) == test.expected)
    }

    struct FrameCase {
        let saved: NSRect?
        let screens: [NSRect]
        let expected: NSRect
    }

    @Test func workspaceMinimumAndInitialFrameIncludeTheTitleBar() async throws {
        _ = NSApplication.shared
        let window = makeWorkspaceTestWindow()
        defer { window.close() }

        let hosting = NSHostingView(
            rootView: WorkspaceView(selection: .constant(.about))
        )
        hosting.sizingOptions = [.minSize]
        window.contentView = hosting

        let expectedSize = NSSize(width: 1_024, height: 600)
        let configured = try await waitForWorkspaceLayout(hosting: hosting) {
            window.minSize == expectedSize && window.frame.size == expectedSize
        }

        #expect(configured)
        #expect(window.minSize == expectedSize)
        #expect(window.frame.size == expectedSize)
    }

    @Test func repeatedAttachmentPreservesAUserResizedFrame() async throws {
        _ = NSApplication.shared
        let window = makeWorkspaceTestWindow()
        defer { window.close() }

        let hosting = NSHostingView(
            rootView: WorkspaceView(selection: .constant(.about))
        )
        hosting.sizingOptions = [.minSize]
        window.contentView = hosting

        let minimumSize = NSSize(width: 1_024, height: 600)
        let configured = try await waitForWorkspaceLayout(hosting: hosting) {
            window.minSize == minimumSize && window.frame.size == minimumSize
        }
        try #require(configured, "minimum: \(window.minSize), frame: \(window.frame), contentLayout: \(window.contentLayoutRect), safeArea: \(hosting.safeAreaInsets)")

        var resizedFrame = window.frame
        resizedFrame.size = NSSize(width: 1_280, height: 800)
        window.setFrame(resizedFrame, display: false)
        try #require(window.frame.size == resizedFrame.size)

        window.contentView = nil
        window.contentView = hosting

        let preserved = try await waitForWorkspaceLayout(hosting: hosting) {
            window.minSize == minimumSize && window.frame.size == resizedFrame.size
        }

        #expect(preserved)
        #expect(window.minSize == minimumSize)
        #expect(window.frame.size == resizedFrame.size)
    }
}

@MainActor
private func makeWorkspaceTestWindow() -> NSWindow {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 500, height: 350),
        styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
        backing: .buffered,
        defer: false
    )
    window.isReleasedWhenClosed = false
    window.isRestorable = false
    window.toolbar = NSToolbar(identifier: "WirePin.Tests.Workspace")
    return window
}

@MainActor
private func waitForWorkspaceLayout(
    hosting: NSView,
    timeout: Duration = .seconds(2),
    condition: @MainActor () -> Bool
) async throws -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    var matchingLayouts = 0

    repeat {
        hosting.layoutSubtreeIfNeeded()
        hosting.needsUpdateConstraints = true
        hosting.updateConstraintsForSubtreeIfNeeded()
        await nextWorkspaceMainQueueTurn()

        if condition() {
            matchingLayouts += 1
            if matchingLayouts == 2 { return true }
        } else {
            matchingLayouts = 0
        }

        try await Task.sleep(for: .milliseconds(10))
    } while ContinuousClock.now < deadline

    return false
}

@MainActor
private func nextWorkspaceMainQueueTurn() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        DispatchQueue.main.async { continuation.resume() }
    }
}
