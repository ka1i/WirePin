import AppKit
import XCTest

final class WirePinUITests: XCTestCase {
    private static let uiTimeoutSeconds: TimeInterval = 5
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testWorkspaceNavigation() async throws {
        let app = workspaceApplication()
        app.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        try await waitFor(stage: "导航测试显示工作区") { window.exists }
        try await waitFor(stage: "导航测试显示接口空状态") { app.staticTexts["接口信息尚未就绪"].exists }
        XCTAssertEqual(window.title, "隧舟 WirePin「接口」")
        let screen = try visibleFrame(containing: window.frame)
        let expected = CGRect(x: screen.midX - 512, y: screen.midY - 300, width: 1_024, height: 600)
        XCTAssertEqual(window.frame.width, expected.width, accuracy: 1)
        XCTAssertEqual(window.frame.height, expected.height, accuracy: 1)
        if screen.width >= expected.width && screen.height >= expected.height {
            XCTAssertEqual(window.frame.midX, expected.midX, accuracy: 1)
            XCTAssertEqual(window.frame.midY, expected.midY, accuracy: 1)
        }
        XCTAssertFalse(app.buttons["连接"].exists)
        XCTAssertFalse(app.buttons["安装后台助手"].exists)

        XCTAssertFalse(app.descendants(matching: .any)["workspace.navigation.overview"].firstMatch.exists)
        let heading = app.staticTexts["接口信息尚未就绪"]
        XCTAssertEqual(heading.frame.midY, window.frame.midY, accuracy: 90)
        app.typeKey("n", modifierFlags: .command)
        XCTAssertEqual(app.windows.count, 1)
        app.buttons["打开设置…"].click()
        try await waitFor(stage: "通过空状态操作打开设置") { app.staticTexts["可信后台助手状态尚未确认"].exists }
        XCTAssertEqual(window.title, "隧舟 WirePin「设置」")

        for (page, heading, title) in [
            ("logs", "日志尚不可用", "日志"),
            ("service", "可信后台助手状态尚未确认", "设置"),
            ("about", "关于页面暂未实现", "关于")
        ] {
            let item = app.descendants(matching: .any)["workspace.navigation.\(page)"].firstMatch
            try await waitFor(stage: "查找 \(page) 导航项") { item.exists }
            item.click()
            try await waitFor(stage: "导航至 \(page)") { app.staticTexts[heading].exists }
            XCTAssertEqual(window.title, "隧舟 WirePin「\(title)」")
        }
    }

    @MainActor
    func testSidebarKeyboardAndVisibility() async throws {
        let app = workspaceApplication()
        app.launch()
        defer { app.terminate() }

        let logs = app.descendants(matching: .any)["workspace.navigation.logs"].firstMatch
        try await waitFor(stage: "显示日志导航") { logs.isHittable }
        logs.click()
        app.typeKey(XCUIKeyboardKey.downArrow.rawValue, modifierFlags: [])
        try await waitFor(stage: "方向键切换设置") { app.staticTexts["可信后台助手状态尚未确认"].exists }

        app.typeKey("s", modifierFlags: [.control, .command])
        try await waitFor(stage: "快捷键收起侧栏") { !logs.isHittable }
        XCTAssertTrue(app.staticTexts["可信后台助手状态尚未确认"].exists)
        app.typeKey("s", modifierFlags: [.control, .command])
        try await waitFor(stage: "快捷键展开侧栏") { logs.isHittable }
        logs.click()
        try await waitFor(stage: "展开后可切换日志") { app.staticTexts["日志尚不可用"].exists }
    }

    @MainActor
    func testSidebarToolbarPreservesMinimumWindowAndNavigation() async throws {
        let app = workspaceApplication()
        app.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        let logs = app.descendants(matching: .any)["workspace.navigation.logs"].firstMatch
        try await waitFor(stage: "工具栏测试显示侧栏") { logs.isHittable }
        try shrinkToMinimum(window)
        let initialFrame = window.frame
        let toggle = window.toolbars.buttons.matching(NSPredicate(
            format: "identifier CONTAINS[c] 'sidebar' OR label CONTAINS[c] 'sidebar' OR label CONTAINS '侧栏' OR label CONTAINS '边栏'"
        )).firstMatch
        XCTAssertTrue(toggle.exists, window.debugDescription)

        for (page, heading, title) in [
            ("logs", "日志尚不可用", "日志"),
            ("service", "可信后台助手状态尚未确认", "设置"),
            ("about", "关于页面暂未实现", "关于")
        ] {
            app.descendants(matching: .any)["workspace.navigation.\(page)"].firstMatch.click()
            try await waitFor(stage: "工具栏测试显示 \(page)") { app.staticTexts[heading].isHittable }
            toggle.click()
            try await waitFor(stage: "\(page) 页面收起侧栏") { !logs.isHittable }
            XCTAssertTrue(app.staticTexts[heading].isHittable)
            XCTAssertEqual(window.frame, initialFrame)
            toggle.click()
            try await waitFor(stage: "\(page) 页面展开侧栏") { logs.isHittable }
            XCTAssertTrue(app.staticTexts[heading].isHittable)
            XCTAssertEqual(window.title, "隧舟 WirePin「\(title)」")
            XCTAssertEqual(window.frame.origin.x, initialFrame.origin.x, accuracy: 1)
            XCTAssertEqual(window.frame.origin.y, initialFrame.origin.y, accuracy: 1)
            XCTAssertEqual(window.frame.width, 1_024, accuracy: 1)
            XCTAssertEqual(window.frame.height, 600, accuracy: 1)
        }

        let enlargedFrame = try enlarge(window)
        toggle.click()
        try await waitFor(stage: "放大窗口后收起侧栏") { !logs.isHittable }
        XCTAssertEqual(window.frame, enlargedFrame)

        try shrinkToMinimum(window)
        toggle.click()
        try await waitFor(stage: "缩到最小窗口后展开侧栏") { logs.isHittable }
        XCTAssertEqual(window.frame.width, 1_024, accuracy: 1)
        XCTAssertEqual(window.frame.height, 600, accuracy: 1)
        XCTAssertTrue(app.staticTexts["关于页面暂未实现"].isHittable)
    }

    @MainActor
    func testRelaunchPreservesEnlargedFrame() async throws {
        try await verifyRelaunchPreservesFrame(quitFromFullScreen: false)
    }

    @MainActor
    func testQuittingFromFullScreenRestoresNormalFrame() async throws {
        try await verifyRelaunchPreservesFrame(quitFromFullScreen: true)
    }

    @MainActor
    private func verifyRelaunchPreservesFrame(quitFromFullScreen: Bool) async throws {
        let app = workspaceApplication()
        app.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        try await waitFor(stage: "窗口就绪") { window.isHittable }
        try shrinkToMinimum(window)
        let enlarged = try enlarge(window)
        if quitFromFullScreen {
            let visible = try visibleFrame(containing: enlarged)
            let fullScreen = window.buttons[XCUIIdentifierFullScreenWindow]
            XCTAssertTrue(fullScreen.exists, window.debugDescription)
            fullScreen.click()
            try await waitFor(stage: "窗口进入全屏") {
                window.frame != enlarged && window.frame.width >= visible.width && window.frame.height >= visible.height
            }
        }
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: Self.uiTimeoutSeconds))
        app.launchEnvironment["WIREPIN_UI_TEST_PREFERENCES"] = "restore"
        app.launch()
        try await waitFor(stage: "重启恢复位置和大小") { app.windows.firstMatch.frame == enlarged }
        try shrinkToMinimum(app.windows.firstMatch)
    }

    @MainActor
    private func workspaceApplication() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launchEnvironment["WIREPIN_UI_TEST_PREFERENCES"] = "fresh"
        return app
    }

    @MainActor
    private func visibleFrame(containing window: CGRect) throws -> CGRect {
        let screens = NSScreen.screens
        let top = try XCTUnwrap(screens.first).frame.maxY
        let frames = screens.map { screen in
            let rect = screen.visibleFrame
            return CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
        }
        return try XCTUnwrap(frames.max { first, second in
            let left = first.intersection(window), right = second.intersection(window)
            return left.width * left.height < right.width * right.height
        })
    }

    @MainActor
    private func enlarge(_ window: XCUIElement) throws -> CGRect {
        let frame = window.frame
        let screen = try visibleFrame(containing: frame)
        let left = frame.minX - screen.minX, right = screen.maxX - frame.maxX
        let above = frame.minY - screen.minY, below = screen.maxY - frame.maxY
        let dx = max(0, min(120, max(left, right) - 8))
        let dy = max(0, min(100, max(above, below) - 8))
        try XCTSkipIf(max(dx, dy) < 12, "当前显示器可用区域不足以放大窗口")
        let fromLeft = left > right, fromTop = above > below
        let corner = window.coordinate(withNormalizedOffset: CGVector(dx: fromLeft ? 0 : 1, dy: fromTop ? 0 : 1))
            .withOffset(CGVector(dx: fromLeft ? 1 : -1, dy: fromTop ? 1 : -1))
        corner.click(forDuration: 0.1, thenDragTo: corner.withOffset(CGVector(dx: fromLeft ? -dx : dx, dy: fromTop ? -dy : dy)))
        let resized = window.frame
        if dx >= 12 { XCTAssertGreaterThan(resized.width, frame.width + dx / 2) }
        if dy >= 12 { XCTAssertGreaterThan(resized.height, frame.height + dy / 2) }
        return resized
    }

    @MainActor
    private func shrinkToMinimum(_ window: XCUIElement) throws {
        let minimum = CGSize(width: 1_024, height: 600)
        guard window.frame.size != minimum else { return }
        let screen = try visibleFrame(containing: window.frame)
        for horizontal in [true, false] {
            let frame = window.frame
            let excess = horizontal ? frame.width - minimum.width : frame.height - minimum.height
            guard excess > 0 else { continue }
            let visible = frame.intersection(screen)
            let starts = horizontal
                ? [CGPoint(x: frame.maxX - 1, y: visible.midY), CGPoint(x: frame.minX + 1, y: visible.midY)]
                : [CGPoint(x: visible.midX, y: frame.maxY - 1), CGPoint(x: visible.midX, y: frame.minY + 1)]
            let edge = try XCTUnwrap(starts.firstIndex(where: screen.contains), "没有可见的窗口缩放边缘")
            let dragPastMinimum: CGFloat = 48
            let offset = (edge == 0 ? -1 : 1) * (excess + dragPastMinimum)
            let start = window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(
                dx: starts[edge].x - frame.minX, dy: starts[edge].y - frame.minY
            ))
            start.click(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(
                dx: horizontal ? offset : 0, dy: horizontal ? 0 : offset
            )))
        }
        XCTAssertEqual(window.frame.width, 1_024, accuracy: 1)
        XCTAssertEqual(window.frame.height, 600, accuracy: 1)
    }

    @MainActor
    func testWorkspaceAppearance() async throws {
        let device = XCUIDevice.shared
        let originalAppearance = device.appearance
        defer { device.appearance = originalAppearance }

        for (appearance, name) in [(XCUIDevice.Appearance.light, "Light"), (.dark, "Dark")] {
            device.appearance = appearance
            let app = workspaceApplication()
            app.launch()
            defer { app.terminate() }

            try await waitFor(stage: "接口空状态") { app.buttons["打开设置…"].isHittable }
            for (page, heading) in [
                ("logs", "日志尚不可用"),
                ("service", "可信后台助手状态尚未确认"),
                ("about", "关于页面暂未实现")
            ] {
                let item = app.descendants(matching: .any)["workspace.navigation.\(page)"].firstMatch
                try await waitFor(stage: "\(name) 外观查找 \(page) 导航项") { item.exists }
                item.click()
                try await waitFor(stage: "\(name) 外观显示 \(page)") { app.staticTexts[heading].exists }
                XCTAssertTrue(app.staticTexts[heading].isHittable)
                let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
                attachment.name = "\(name)-\(page)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    @MainActor
    private func waitFor(
        stage: String,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(Self.uiTimeoutSeconds))
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("等待超时：\(stage)", file: file, line: line)
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @MainActor
    func testLaunchPerformance() throws {
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            workspaceApplication().launch()
        }
    }
}
