import AppKit
import SwiftUI
import Testing
import WirePinCore
@testable import WirePin

@Suite(.serialized) @MainActor
struct ConfigurationImportSectionTests {
    @Test func nameSheetSurvivesValidationAndConflictThenDismissesAfterSuccess() async throws {
        let source = Data("[Interface]\nPrivateKey = dwdtCnMYpX08FsFyUbJmRd9ML4frwJkqsXf7pR25LCo=\n[Peer]\nPublicKey = AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=\n".utf8)
        let record = try StoredConfiguration(interfaceName: InterfaceName("wg1"), displayName: ConfigurationDisplayName("办公室"), source: source)
        let (releaseConflict, continuation) = AsyncStream<Void>.makeStream()
        defer { continuation.finish() }
        let model = ConfigurationWorkspaceModel(readFile: { _ in ConfigurationImportFile(source: source, suggestedName: "办公室") }, list: { ConfigurationList(configurations: [record]) }, importConfiguration: { _, name, displayName in
            #expect(displayName.value == "办公室")
            if name.value == "wg0" {
                var iterator = releaseConflict.makeAsyncIterator()
                _ = await iterator.next()
                throw ConfigurationClientError.rejected(.nameConflict)
            }
            return record
        })
        let health = HelperHealthModel { throw HelperClientError.connectionInvalidated }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.contentView = NSHostingView(rootView: ConfigurationImportSection(model: model, health: health))
        window.orderFront(nil)
        defer { window.close() }

        await model.importFile(URL(fileURLWithPath: "/fixture.conf"))
        try await waitFor { window.sheets.count == 1 }
        await model.confirmName("../bad")
        #expect(model.needsName)
        #expect(window.sheets.count == 1)

        let conflictingImport = Task { await model.confirmName("wg0") }
        try await waitFor { model.importState == .importing && window.sheets.isEmpty }
        continuation.yield(())
        await conflictingImport.value
        try await waitFor { model.needsName && window.sheets.count == 1 }

        await model.confirmName("wg1")
        try await waitFor { window.sheets.isEmpty }
        #expect(model.importState == .imported(record.interfaceName))
        #expect(model.lastImportedName == "wg1")
    }

    private func waitFor(_ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        var consecutiveMatches = 0
        while ContinuousClock.now < deadline {
            if condition() {
                consecutiveMatches += 1
                if consecutiveMatches == 2 { return }
            } else {
                consecutiveMatches = 0
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw SheetTimeout()
    }

    private struct SheetTimeout: Error {}
}
