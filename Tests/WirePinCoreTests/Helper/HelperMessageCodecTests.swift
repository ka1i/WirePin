import Foundation
import Testing
@testable import WirePinCore

@Suite struct HelperMessageCodecTests {
    private struct ExtensionFixture: Encodable {
        let extensionData: Data
    }
    private struct TextFixture: Encodable {
        let text: String
    }
    @Test func encodingChecksFinalJSONSizeAfterNestedDataExpansion() throws {
        let expanded = ExtensionFixture(extensionData: Data(repeating: 0, count: 786_432))
        #expect(throws: HelperProtocolError.messageTooLarge) { try HelperMessageCodec.encodeMessage(expanded) }
        let exact = try HelperMessageCodec.encodeMessage(TextFixture(text: String(repeating: "a", count: 1_048_565)))
        #expect(exact.count == 1_048_576)
        #expect(throws: HelperProtocolError.messageTooLarge) {
            try HelperMessageCodec.encodeMessage(TextFixture(text: String(repeating: "a", count: 1_048_566)))
        }
    }
}
