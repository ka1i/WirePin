import Foundation
import Testing
@testable import WirePinCore

struct ConfigurationRuntimeSourceTests {
    @Test func rendersAcceptedEncodingsAsExecutableConfiguration() throws {
        let key = Data(repeating: 1, count: 32).base64EncodedString()
        let peer = Data(repeating: 2, count: 32).base64EncodedString()
        let source = Data(("\u{feff}[Interface]\rPrivateKey = \(key)\rAddress = 10.0.0.2/24\r[Peer]\rPublicKey = \(peer)\rAllowedIPs = 0.0.0.0/0\r").utf8)
        let rendered = try ConfigurationRuntimeSource.render(source)
        #expect(!rendered.contains(13))
        #expect(rendered.starts(with: Data("[Interface]\n".utf8)))
        #expect(try ConfigurationParser.parse(rendered).summary.interfacePublicKey == ConfigurationParser.parse(source).summary.interfacePublicKey)
        #expect(source.starts(with: [0xef, 0xbb, 0xbf]))
    }
}
