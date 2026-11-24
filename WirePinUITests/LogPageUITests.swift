import AppKit
import XCTest

final class LogPageUITests: XCTestCase {
    @MainActor
    func testSelectionCopyAndAttachedExportCancellation() throws {
        continueAfterFailure = false
        // Run only the isolated build and restore its preferences after the test.
        let products = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let appBundle = try XCTUnwrap(Bundle(url: products.appendingPathComponent("WirePin.app")))
        let identifier = try XCTUnwrap(appBundle.bundleIdentifier)
        try XCTSkipUnless(identifier.hasSuffix(".LogTests"), "使用 .LogTests 独立应用标识运行日志 UI 测试")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: identifier))
        let original = defaults.persistentDomain(forName: identifier)
        addTeardownBlock { @MainActor in
            if let original { defaults.setPersistentDomain(original, forName: identifier) }
            else { defaults.removePersistentDomain(forName: identifier) }
        }
        let clipboard = NSPasteboard.general
        let previous = (clipboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
        addTeardownBlock { @MainActor in
            clipboard.clearContents()
            clipboard.writeObjects(previous.map { data in
                let item = NSPasteboardItem()
                for (type, value) in data { item.setData(value, forType: type) }
                return item
            })
        }
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-com.ixayda.wirepin.helper-setup-presented", "YES"]
        app.launchEnvironment["WIREPIN_UI_TEST_PREFERENCES"] = "fresh"
        app.launch()
        addTeardownBlock { @MainActor in app.terminate() }
        app.descendants(matching: .any)["workspace.navigation.logs"].firstMatch.click()
        let text = app.textViews["workspace.logs.text"]
        XCTAssertTrue(text.waitForExistence(timeout: 8))
        let visibleText = try XCTUnwrap(text.value as? String)
        XCTAssertTrue(visibleText.contains("[WirePin] 隧舟 App 已启动"))
        let device = XCUIDevice.shared
        let appearance = device.appearance
        addTeardownBlock { @MainActor in device.appearance = appearance }
        for (scheme, name) in [(XCUIDevice.Appearance.light, "light"), (.dark, "dark")] {
            device.appearance = scheme
            let attachment = XCTAttachment(screenshot: app.windows["workspace"].screenshot())
            attachment.name = "logs-live-\(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        text.click()
        text.typeKey("a", modifierFlags: .command)
        text.typeKey("c", modifierFlags: .command)
        XCTAssertEqual(clipboard.string(forType: .string), visibleText)
        app.buttons["workspace.logs.copy"].click()
        XCTAssertEqual(clipboard.string(forType: .string), visibleText)
        XCTAssertTrue(app.descendants(matching: .any)["workspace.logs.feedback"].firstMatch.waitForNonExistence(timeout: 5))
        app.buttons["workspace.logs.export"].click()
        let sheet = app.windows["workspace"].sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        sheet.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["workspace.logs.feedback"].firstMatch.exists)
        XCTAssertTrue(text.exists)
    }
}
