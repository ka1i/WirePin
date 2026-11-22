import Foundation
import Testing
@testable import WirePinCore

struct TunnelStatisticsTests {
    private let key = Data(repeating: 1, count: 32).base64EncodedString()
    @Test func preservesRuntimeAllowedIPsAcrossTheReply() throws {
        let sample = try TunnelStatistics(name: InterfaceName("wg0"),
            dump: "private\tpublic\t51820\toff\n\(key)\tsecret\t(none)\t10.8.0.0/16,::/0\t0\t10\t20\t0\n")
        let encoded = try JSONEncoder().encode(sample)
        let payload = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let peers = try #require(payload["peers"] as? [[String: Any]])
        #expect(peers.first?["allowedIPs"] as? [String] == ["10.8.0.0/16", "::/0"])
        let decoded = try JSONDecoder().decode(TunnelStatistics.self, from: encoded)
        #expect(decoded.peers.first?.allowedIPs == ["10.8.0.0/16", "::/0"])
    }

    @Test(arguments: ["not-a-prefix", "10.0.0.0/33", "::/129", "10.0.0.0/8,"])
    func rejectsMalformedRuntimeAllowedIPs(_ prefixes: String) throws {
        #expect(throws: (any Error).self) {
            try TunnelStatistics(name: InterfaceName("wg0"),
                dump: "private\tpublic\t51820\toff\n\(key)\tsecret\t(none)\t\(prefixes)\t0\t10\t20\t0\n")
        }
    }

    @Test func discardsSecretsAndCalculatesRates() throws {
        let first = try sample(rx: 100, tx: 200, time: 10)
        let next = try sample(rx: 300, tx: 500, time: 12)
        let encoded = String(decoding: try JSONEncoder().encode(next), as: UTF8.self)
        #expect(!encoded.contains("PRIVATE_SECRET"))
        #expect(!encoded.contains("PRESHARED_SECRET"))
        #expect(TunnelTransferRates(previous: first, current: next).received == 100)
        #expect(TunnelTransferRates(previous: next, current: first).received == 0)
        #expect(next.peers.first?.lastHandshake == nil)
        #expect(next.listenPort == 0)
    }
    @Test func preservesTheObservedListenPortAcrossTheReply() throws {
        let sample = try TunnelStatistics(name: InterfaceName("wg0"), dump: "PRIVATE_SECRET\tpub\t51820\toff\n")
        #expect(sample.listenPort == 51820)
        let data = try JSONEncoder().encode(sample)
        #expect(try JSONDecoder().decode(TunnelStatistics.self, from: data).listenPort == 51820)
        #expect(!String(decoding: data, as: UTF8.self).contains("PRIVATE_SECRET"))
    }
    @Test func olderRepliesWithoutAListenPortRemainReadable() throws {
        let sample = try sample(rx: 0, tx: 0, time: 10)
        var payload = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(sample)) as? [String: Any])
        payload.removeValue(forKey: "listenPort")
        let decoded = try JSONDecoder().decode(TunnelStatistics.self, from: JSONSerialization.data(withJSONObject: payload))
        #expect(decoded.listenPort == nil)
        #expect(decoded.peers == sample.peers)
    }
    @Test(arguments: ["-1", "65536", "port"])
    func rejectsMalformedListenPorts(port: String) throws {
        #expect(throws: HelperProtocolError.invalidRequest) {
            try TunnelStatistics(name: InterfaceName("wg0"), dump: "private\tpublic\t\(port)\toff\n")
        }
    }
    @Test func rejectsMalformedCounters() throws {
        #expect(throws: (any Error).self) {
            try TunnelStatistics(name: InterfaceName("wg0"), dump: "a\tb\t51820\td\n\(key)\tsecret\t(none)\t(none)\t0\t-1\t0\t0")
        }
    }
    private func sample(rx: Int, tx: Int, time: TimeInterval) throws -> TunnelStatistics {
        try TunnelStatistics(name: InterfaceName("wg0"), dump: "PRIVATE_SECRET\tpub\t0\toff\n\(key)\tPRESHARED_SECRET\t(none)\t(none)\t0\t\(rx)\t\(tx)\t0", sampledAt: Date(timeIntervalSince1970: time))
    }
}
