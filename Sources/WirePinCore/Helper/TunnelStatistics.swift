import Foundation

public struct TunnelStatistics: Codable, Equatable, Sendable {
    public struct Peer: Codable, Equatable, Sendable {
        public let publicKey: String
        public let endpoint: String?
        /// Nil means the helper did not report this field; an empty array means no allowed IPs.
        public let allowedIPs: [String]?
        public let lastHandshake: Date?
        public let receivedBytes: UInt64
        public let transmittedBytes: UInt64
    }
    public let name: InterfaceName
    public let sampledAt: Date
    /// Absent in replies from helpers that do not yet report the interface port.
    public let listenPort: UInt16?
    public let peers: [Peer]

    /// Retains public runtime fields and discards private and preshared keys.
    public init(name: InterfaceName, dump: String, sampledAt: Date = Date()) throws {
        let rows = dump.split(separator: "\n")
        guard let interfaceRow = rows.first, rows.count <= 1_025 else {
            throw HelperProtocolError.invalidRequest
        }
        let interface = interfaceRow.split(separator: "\t", omittingEmptySubsequences: false)
        guard interface.count == 4, let listenPort = UInt16(interface[2]) else {
            throw HelperProtocolError.invalidRequest
        }
        var peers: [Peer] = []
        for row in rows.dropFirst() {
            let fields = row.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 8, let handshake = UInt64(fields[4]),
                  let rx = UInt64(fields[5]), let tx = UInt64(fields[6]) else { throw HelperProtocolError.invalidRequest }
            _ = try WireGuardPublicKey(base64Encoded: fields[0])
            let endpoint = fields[2] == "(none)" ? nil : fields[2]
            if let endpoint { _ = try WireGuardEndpoint(endpoint) }
            let allowedIPs = fields[3] == "(none)" ? [] : fields[3].split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            for prefix in allowedIPs { _ = try IPNetworkPrefix(prefix) }
            peers.append(Peer(publicKey: fields[0], endpoint: endpoint, allowedIPs: allowedIPs,
                              lastHandshake: handshake == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(handshake)),
                              receivedBytes: rx, transmittedBytes: tx))
        }
        self.name = name; self.sampledAt = sampledAt; self.listenPort = listenPort; self.peers = peers
    }

    public var receivedBytes: UInt64 { peers.reduce(0) { $0.addingReportingOverflow($1.receivedBytes).overflow ? UInt64.max : $0 + $1.receivedBytes } }
    public var transmittedBytes: UInt64 { peers.reduce(0) { $0.addingReportingOverflow($1.transmittedBytes).overflow ? UInt64.max : $0 + $1.transmittedBytes } }
}

public struct TunnelTransferRates: Equatable, Sendable {
    public let received: Double
    public let transmitted: Double
    public init(previous: TunnelStatistics?, current: TunnelStatistics) {
        guard let previous, previous.name == current.name,
              current.sampledAt > previous.sampledAt,
              current.receivedBytes >= previous.receivedBytes, current.transmittedBytes >= previous.transmittedBytes else {
            received = 0; transmitted = 0; return
        }
        let seconds = current.sampledAt.timeIntervalSince(previous.sampledAt)
        received = Double(current.receivedBytes - previous.receivedBytes) / seconds
        transmitted = Double(current.transmittedBytes - previous.transmittedBytes) / seconds
    }
}
