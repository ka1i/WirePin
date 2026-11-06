import Foundation

enum ConfigurationTestFixtures {
    static let privateKey = "dwdtCnMYpX08FsFyUbJmRd9ML4frwJkqsXf7pR25LCo="
    static let interfacePublicKey = "hSDwCYkwp1R0i33ctD73Wg2/Og0mOBr066SpjqqbTmo="
    static let presharedKey = Data(repeating: 0x55, count: 32).base64EncodedString()
    static func peerKey(_ index: Int = 1) -> String { Data(repeating: UInt8(index), count: 32).base64EncodedString() }
    static var interface: String { "[Interface]\nPrivateKey = \(privateKey)" }
    static func peer(_ index: Int = 1, fields: String = "") -> String {
        "[Peer]\nPublicKey = \(peerKey(index))" + (fields.isEmpty ? "" : "\n" + fields)
    }
    static var minimal: String { interface + "\n" + peer() }
}
