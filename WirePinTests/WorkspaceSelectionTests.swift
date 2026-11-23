import Testing
@testable import WirePin

struct WorkspaceSelectionTests {
    @Test func removedSelectionFallsBackToTheFirstRemainingInterface() {
        #expect(WorkspaceSelection.reconciled(.interface("wg0"), available: ["wg1", "wg2"]) == .interface("wg1"))
        #expect(WorkspaceSelection.reconciled(.interface("wg0"), available: []) == nil)
        #expect(WorkspaceSelection.reconciled(.interface("wg1"), available: ["wg0", "wg1"]) == .interface("wg1"))
        #expect(WorkspaceSelection.reconciled(.service, available: ["wg0"]) == .service)
        #expect(WorkspaceSelection.reconciled(nil, available: ["wg0"]) == .interface("wg0"))
    }
}
