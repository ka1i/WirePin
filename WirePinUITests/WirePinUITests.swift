import AppKit
import CoreGraphics
import XCTest

final class WirePinUITests: XCTestCase {
    private static let uiTimeoutSeconds: TimeInterval = 5
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testConfigurationListCanReloadWithoutInventingInstallationState() {
        let app = workspaceApplication()
        app.launch()
        defer { app.terminate() }
        let reload = app.buttons["workspace.configurations.refresh"]
        XCTAssertTrue(reload.waitForExistence(timeout: Self.uiTimeoutSeconds))
        XCTAssertTrue(app.staticTexts["无法载入接口"].waitForExistence(timeout: Self.uiTimeoutSeconds))
        reload.click()
        XCTAssertFalse(app.staticTexts["助手未安装"].exists)
        XCTAssertFalse(app.buttons["连接"].exists)
    }

    @MainActor
    func testMenuWarningKeepsCompactWidthInBothAppearances() throws {
        let device = XCUIDevice.shared
        let original = device.appearance
        defer { device.appearance = original }
        for (appearance, name) in [(XCUIDevice.Appearance.light, "light"), (.dark, "dark")] {
            device.appearance = appearance
            let app = try menuApplication()
            app.launch()
            defer { app.terminate() }
            let workspace = app.windows["workspace"]
            XCTAssertTrue(workspace.waitForExistence(timeout: Self.uiTimeoutSeconds))
            app.activate()
            workspace.click()
            let status = app.menuBars.statusItems["menu.status"]
            XCTAssertTrue(status.waitForExistence(timeout: Self.uiTimeoutSeconds))
            status.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
            let warning = app.descendants(matching: .any)["menu.warning"].firstMatch
            XCTAssertTrue(warning.waitForExistence(timeout: Self.uiTimeoutSeconds))
            let panel = app.descendants(matching: .any)["menu.panel"].firstMatch
            XCTAssertEqual(panel.frame.width, 216, accuracy: 1)
            let screenshot = panel.screenshot()
            let attachment = XCTAttachment(screenshot: screenshot)
            attachment.name = "menu-live-\(name)-warning"
            attachment.lifetime = .keepAlways
            add(attachment)
            app.buttons["menu.quit"].typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(panel.waitForNonExistence(timeout: Self.uiTimeoutSeconds))
            let statusScreenshot = status.screenshot()
            let statusAttachment = XCTAttachment(screenshot: statusScreenshot)
            statusAttachment.name = "menu-status-live-\(name)-warning"
            statusAttachment.lifetime = .keepAlways
            add(statusAttachment)
            XCTAssertGreaterThan(try orangeIconPixels(in: statusScreenshot), 12, "真实菜单栏应保留橙色 Logo，不能被系统转回单色")
        }
    }

    @MainActor
    func testEscapeDismissesOnlyTheMenu() throws {
        let app = try menuApplication()
        app.launch()
        defer { app.terminate() }
        let workspace = app.windows["workspace"]
        let status = app.menuBars.statusItems["menu.status"]
        XCTAssertTrue(workspace.waitForExistence(timeout: Self.uiTimeoutSeconds))
        app.activate()
        workspace.click()
        XCTAssertTrue(status.waitForExistence(timeout: Self.uiTimeoutSeconds))
        status.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        let quit = app.buttons["menu.quit"]
        XCTAssertTrue(quit.waitForExistence(timeout: Self.uiTimeoutSeconds))
        quit.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(quit.waitForNonExistence(timeout: Self.uiTimeoutSeconds))
        XCTAssertTrue(workspace.exists)
        XCTAssertTrue(status.exists)
    }

    @MainActor
    func testMenuReopensOneWorkspaceAndQuits() async throws {
        let app = try menuApplication()
        app.launch()
        defer { app.terminate() }
        let workspace = app.windows["workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: Self.uiTimeoutSeconds))
        let status = app.menuBars.statusItems["menu.status"]
        XCTAssertTrue(status.waitForExistence(timeout: Self.uiTimeoutSeconds))

        let resized = try enlarge(workspace)
        let process = try XCTUnwrap(NSWorkspace.shared.frontmostApplication)
        XCTAssertEqual(process.bundleURL?.lastPathComponent, "WirePin.app")
        XCTAssertEqual(process.activationPolicy, .regular)
        for state in ["open", "minimized", "closed"] {
            app.buttons["打开设置"].click()
            var minimizedWindow: CGWindowID?
            if state == "closed" {
                workspace.buttons[XCUIIdentifierCloseWindow].click()
                try await waitFor(stage: "关窗后隐藏 Dock，保留菜单栏") {
                    !workspace.exists && status.exists && process.activationPolicy == .accessory
                }
            } else if state == "minimized" {
                let window = try visibleWorkspaceID(frame: workspace.frame)
                minimizedWindow = window
                workspace.buttons[XCUIIdentifierMinimizeWindow].click()
                try await waitFor(stage: "最小化后原窗口已离开屏幕") { self.isOnScreen(window) == false }
                XCTAssertEqual(process.activationPolicy, .regular)
            }
            status.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
            let open = app.buttons["menu.openWorkspace"]
            XCTAssertTrue(open.waitForExistence(timeout: Self.uiTimeoutSeconds))
            open.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
            try await waitFor(stage: "菜单显示唯一工作区并恢复 Dock") {
                workspace.isHittable && app.windows.count == 1 && process.activationPolicy == .regular
            }
            if let minimizedWindow {
                XCTAssertEqual(isOnScreen(minimizedWindow), true, "菜单应还原原窗口，而不是创建新窗口")
            }
            XCTAssertEqual(workspace.title, "隧舟 WirePin「接口」")
            XCTAssertEqual(workspace.frame, resized)
        }
        status.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        app.buttons["menu.quit"].click()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: Self.uiTimeoutSeconds))
    }

    @MainActor
    func testAboutCommandOpensLicenseInWorkspace() async throws {
        let app = workspaceApplication()
        app.launch()
        defer { app.terminate() }
        let window = app.windows["workspace"]
        XCTAssertTrue(window.waitForExistence(timeout: Self.uiTimeoutSeconds))
        window.click()
        app.menuBars.menuBarItems["WirePin"].click()
        app.menuItems["关于隧舟 WirePin"].click()
        let license = window.buttons["WirePin · AGPLv3 许可证"]
        XCTAssertTrue(license.waitForExistence(timeout: Self.uiTimeoutSeconds))
        XCTAssertEqual(app.windows.count, 1)
        XCTAssertEqual(window.title, "隧舟 WirePin「关于」")
        license.click()
        let sheet = window.sheets.firstMatch
        let document = sheet.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "GNU AFFERO GENERAL PUBLIC LICENSE", "GNU AFFERO GENERAL PUBLIC LICENSE")).firstMatch
        XCTAssertTrue(document.waitForExistence(timeout: Self.uiTimeoutSeconds))
        sheet.buttons["关闭"].click()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: Self.uiTimeoutSeconds))
        XCTAssertTrue(license.isHittable)
    }

    @MainActor
    func testGeneralSettingsPersistsMenuFocusRing() throws {
        let app = workspaceApplication()
        func openSettings() {
            app.activate()
            let entry = app.buttons["打开设置"]
            XCTAssertTrue(entry.waitForExistence(timeout: Self.uiTimeoutSeconds))
            entry.click()
        }
        app.launch()
        defer { app.terminate() }
        openSettings()
        let login = app.descendants(matching: .any)["settings.launchAtLogin"].firstMatch
        let focus = app.descendants(matching: .any)["settings.menuFocusRing"].firstMatch
        XCTAssertTrue(login.waitForExistence(timeout: Self.uiTimeoutSeconds))
        func switchValue() throws -> Bool {
            let value = focus.value
            if let number = value as? NSNumber { return number.boolValue }
            return try XCTUnwrap((value as? String).flatMap(Int.init)) != 0
        }
        let original = try switchValue()
        focus.click()
        let changed = try switchValue()
        XCTAssertNotEqual(changed, original)
        app.terminate()
        app.launch()
        openSettings()
        XCTAssertEqual(try switchValue(), changed)
        focus.click()
        XCTAssertEqual(try switchValue(), original)
    }

    @MainActor
    func testSettingsObservesHomebrewWithoutOfferingPartialImport() throws {
        let app = workspaceApplication()
        app.launch()
        defer { app.terminate() }
        app.buttons["打开设置"].click()
        XCTAssertTrue(app.staticTexts["运行环境"].waitForExistence(timeout: Self.uiTimeoutSeconds))
        XCTAssertFalse(app.buttons["检查配置…"].exists)
        let importButton = app.buttons["导入配置…"]
        XCTAssertTrue(importButton.exists)
        XCTAssertFalse(importButton.isEnabled)
        let status = app.staticTexts["settings.tools.status"]
        let finished = NSPredicate { _, _ in
            guard status.exists else { return false }
            let text = status.value as? String ?? status.label
            return !text.isEmpty && !text.contains("正在检测") && !text.contains("尚未检测")
        }
        app.buttons["settings.tools.refresh"].click()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: finished, object: nil)], timeout: Self.uiTimeoutSeconds), .completed)
        let attachment = XCTAttachment(string: status.value as? String ?? status.label)
        attachment.name = "WireGuard tools observation"
        attachment.lifetime = .keepAlways
        add(attachment)
        let helperStatus = app.staticTexts["settings.helper.status"]
        XCTAssertTrue(helperStatus.waitForExistence(timeout: Self.uiTimeoutSeconds))
        let helperUnavailable = NSPredicate { _, _ in
            let text = helperStatus.value as? String ?? helperStatus.label
            return text.contains("无法连接助手")
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: helperUnavailable, object: nil)], timeout: Self.uiTimeoutSeconds), .completed)
        XCTAssertTrue(app.buttons["settings.helper.refresh"].isEnabled)
    }

    @MainActor
    func testMaintenanceConfirmationCanBeCancelledWithoutAuthorization() {
        let app = workspaceApplication()
        app.launch()
        defer { app.terminate() }
        app.buttons["打开设置"].click()
        let scroll = app.scrollViews.containing(.staticText, identifier: "运行环境").firstMatch
        let diagnose = app.buttons["settings.helper.diagnose"]
        XCTAssertTrue(diagnose.waitForExistence(timeout: Self.uiTimeoutSeconds), scroll.debugDescription)
        scroll.scroll(byDeltaX: 0, deltaY: -600)
        XCTAssertTrue(diagnose.isHittable)
        for title in ["运行诊断", "安装修复", "重启助手", "卸载助手"] {
            let button = app.buttons[title]
            XCTAssertTrue(button.exists, title)
            XCTAssertTrue(button.isEnabled, title)
        }
        XCTAssertFalse(app.buttons["settings.helper.install"].exists)
        let setup = app.buttons["settings.helper.repair"]
        XCTAssertEqual(app.buttons.matching(identifier: "settings.helper.repair").count, 1)
        XCTAssertTrue(setup.isEnabled)
        XCTAssertFalse(app.staticTexts["settings.helper.installStatus"].exists)
        XCTAssertFalse(app.staticTexts["settings.helper.maintenanceStatus"].exists)
        setup.click()
        let setupCancel = app.buttons["取消"]
        XCTAssertTrue(setupCancel.waitForExistence(timeout: Self.uiTimeoutSeconds))
        XCTAssertTrue(app.staticTexts["使用当前 App 提供的版本安装、更新或修复助手。已有配置和显示名称记录会保留；更新或修复前需先断开受管接口。操作需要 macOS 管理员授权。"].exists)
        setupCancel.click()
        XCTAssertFalse(app.staticTexts["等待管理员授权并安装或修复助手…"].exists)
        scroll.scroll(byDeltaX: 0, deltaY: -500)
        app.buttons["settings.helper.uninstall"].click()
        let cancel = app.buttons["取消"]
        XCTAssertTrue(cancel.waitForExistence(timeout: Self.uiTimeoutSeconds))
        XCTAssertTrue(app.staticTexts["当前隧道将断开，助手及其运行工具将移除。配置及显示名称记录会保留。"].exists)
        let confirmationImage = XCTAttachment(screenshot: app.screenshot())
        confirmationImage.name = "helper-uninstall-confirmation"
        confirmationImage.lifetime = .keepAlways
        add(confirmationImage)
        cancel.click()
        XCTAssertTrue(app.buttons["settings.helper.uninstall"].isEnabled)
        XCTAssertFalse(app.staticTexts["等待管理员授权并执行维护…"].exists)

    }

    @MainActor
    func testWorkspaceNavigation() async throws {
        let app = workspaceApplication()
        app.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        try await waitFor(stage: "导航测试显示工作区") { window.exists }
        try await waitFor(stage: "导航测试显示接口空状态") { app.staticTexts["无法载入接口"].exists }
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

        XCTAssertFalse(app.descendants(matching: .any)["workspace.navigation.overview"].firstMatch.exists)
        let heading = app.staticTexts["无法载入接口"]
        XCTAssertEqual(heading.frame.midY, window.frame.midY, accuracy: 90)
        app.typeKey("n", modifierFlags: .command)
        XCTAssertEqual(app.windows.count, 1)
        app.buttons["打开设置"].click()
        try await waitFor(stage: "通过空状态操作打开设置") { app.staticTexts["通用"].exists }
        XCTAssertEqual(window.title, "隧舟 WirePin「设置」")

        for (page, heading, title) in [
            ("logs", "workspace.logs.heading", "日志"),
            ("service", "通用", "设置"),
            ("about", "workspace.about.description", "关于")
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
        app.windows["workspace"].click()
        try await waitFor(stage: "显示日志导航") { logs.isHittable }
        logs.click()
        app.typeKey(XCUIKeyboardKey.downArrow.rawValue, modifierFlags: [])
        try await waitFor(stage: "方向键切换设置") { app.staticTexts["通用"].exists }

        app.typeKey("s", modifierFlags: [.control, .command])
        try await waitFor(stage: "快捷键收起侧栏") { !logs.isHittable }
        XCTAssertTrue(app.staticTexts["通用"].exists)
        app.typeKey("s", modifierFlags: [.control, .command])
        try await waitFor(stage: "快捷键展开侧栏") { logs.isHittable }
        logs.click()
        try await waitFor(stage: "展开后可切换日志") { app.staticTexts["workspace.logs.heading"].exists }
    }

    @MainActor
    func testSidebarToolbarPreservesMinimumWindowAndNavigation() async throws {
        let app = workspaceApplication()
        app.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        let logs = app.descendants(matching: .any)["workspace.navigation.logs"].firstMatch
        window.click()
        try await waitFor(stage: "工具栏测试显示侧栏") { logs.isHittable }
        try shrinkToMinimum(window)
        let initialFrame = window.frame
        let toggle = window.toolbars.buttons.matching(NSPredicate(
            format: "identifier CONTAINS[c] 'sidebar' OR label CONTAINS[c] 'sidebar' OR label CONTAINS '侧栏' OR label CONTAINS '边栏'"
        )).firstMatch
        XCTAssertTrue(toggle.exists, window.debugDescription)

        for (page, heading, title) in [
            ("logs", "workspace.logs.heading", "日志"),
            ("service", "通用", "设置"),
            ("about", "workspace.about.description", "关于")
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
        XCTAssertTrue(app.staticTexts["workspace.about.description"].isHittable)
    }

    @MainActor
    func testSystemReopenRestoresOneWorkspaceAndDock() async throws {
        let app = workspaceApplication()
        app.launch()
        defer { app.terminate() }
        let workspace = app.windows["workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: Self.uiTimeoutSeconds))
        workspace.click()
        let process = try XCTUnwrap(NSWorkspace.shared.frontmostApplication)
        let url = try XCTUnwrap(process.bundleURL)
        XCTAssertEqual(url.lastPathComponent, "WirePin.app")
        let id = try visibleWorkspaceID(frame: workspace.frame)
        workspace.buttons[XCUIIdentifierMinimizeWindow].click()
        try await waitFor(stage: "系统重开前工作区已最小化") { self.isOnScreen(id) == false }
        let reopened = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
        XCTAssertEqual(reopened.processIdentifier, process.processIdentifier)
        try await waitFor(stage: "系统还原原工作区") {
            self.isOnScreen(id) == true && workspace.isHittable && app.windows.count == 1 && process.activationPolicy == .regular
        }
        workspace.buttons[XCUIIdentifierCloseWindow].click()
        try await waitFor(stage: "系统重开前工作区已关闭") {
            !workspace.exists && process.activationPolicy == .accessory
        }
        let reopenedAfterClose = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
        XCTAssertEqual(reopenedAfterClose.processIdentifier, process.processIdentifier)
        try await waitFor(stage: "系统重开工作区并恢复 Dock") {
            workspace.isHittable && app.windows.count == 1 && process.activationPolicy == .regular
        }
    }

    @MainActor
    func testResizingReopenedWorkspacePersistsAcrossRelaunch() async throws {
        let app = workspaceApplication()
        app.launch()
        defer { app.terminate() }
        let workspace = app.windows["workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: Self.uiTimeoutSeconds))
        try shrinkToMinimum(workspace)
        workspace.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertTrue(workspace.waitForNonExistence(timeout: Self.uiTimeoutSeconds))
        app.menuBars.statusItems["menu.status"].click()
        app.buttons["menu.openWorkspace"].click()
        try await waitFor(stage: "重开工作区后可调整大小") { workspace.isHittable }
        let resized = try enlarge(workspace)
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: Self.uiTimeoutSeconds))
        app.launchEnvironment["WIREPIN_UI_TEST_PREFERENCES"] = "restore"
        app.launch()
        try await waitFor(stage: "重启保留重开后调整的位置和尺寸") { workspace.exists && workspace.frame == resized }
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
            window.click()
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
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-com.ixayda.wirepin.helper-setup-presented", "YES"]
        app.launchEnvironment["WIREPIN_UI_TEST_PREFERENCES"] = "fresh"
        return app
    }

    @MainActor
    private func orangeIconPixels(in screenshot: XCUIScreenshot) throws -> Int {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: screenshot.pngRepresentation))
        var count = 0
        // The icon occupies the leading part of the status item; exclude its title.
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<min(bitmap.pixelsWide / 3, bitmap.pixelsHigh * 2) {
                // Screenshots can use a wide-gamut display profile; compare hue after converting to sRGB.
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
                color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
                if (0.03...0.17).contains(hue), saturation > 0.4, brightness > 0.45 { count += 1 }
            }
        }
        return count
    }

    @MainActor
    private func menuApplication() throws -> XCUIApplication {
        let app = workspaceApplication()
        let screen = try XCTUnwrap(NSScreen.screens.first).visibleFrame
        let preferences = try XCTUnwrap(UserDefaults(suiteName: "com.ixayda.WirePin.workspace-ui-tests"))
        // Keep the window beside the status item: XCUITest cannot reliably target extras on another display.
        let frame = NSRect(x: screen.midX - 512, y: screen.midY - 300, width: 1_024, height: 600)
        preferences.set(NSStringFromRect(frame), forKey: "workspace.windowFrame")
        app.launchEnvironment["WIREPIN_UI_TEST_PREFERENCES"] = "restore"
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

            try await waitFor(stage: "接口空状态") { app.buttons["打开设置"].isHittable }
            for (page, heading) in [
                ("logs", "workspace.logs.heading"),
                ("service", "通用"),
                ("about", "workspace.about.description")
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
    private func visibleWorkspaceID(frame: CGRect) throws -> CGWindowID {
        let frontmost = try XCTUnwrap(NSWorkspace.shared.frontmostApplication)
        let windows = try XCTUnwrap(CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]])
        let matches = windows.filter { window in
            guard window[kCGWindowOwnerPID as String] as? pid_t == frontmost.processIdentifier,
                  window[kCGWindowLayer as String] as? Int == 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary else { return false }
            return CGRect(dictionaryRepresentation: bounds) == frame
        }
        XCTAssertEqual(matches.count, 1)
        return try XCTUnwrap(matches.first?[kCGWindowNumber as String] as? CGWindowID)
    }

    private func isOnScreen(_ window: CGWindowID) -> Bool? {
        guard let entries = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else { return nil }
        return entries.contains { $0[kCGWindowNumber as String] as? CGWindowID == window }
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
