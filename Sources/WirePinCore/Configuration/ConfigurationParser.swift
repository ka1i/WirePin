import Foundation

public enum ConfigurationParser {
    public static let maximumBytes = 262_144
    public static let maximumPeers = 64

    public static func parse(_ source: Data) throws -> ParsedConfiguration {
        try scan(source, collectingLocations: false).configuration
    }

    typealias FieldLocation = (section: ConfigurationParseError.Section, field: ConfigurationParseError.Field, range: Range<Int>)

    static func fieldLocations(in source: Data) throws -> [FieldLocation] {
        try scan(source, collectingLocations: true).locations
    }

    private static func scan(_ source: Data, collectingLocations: Bool) throws -> (configuration: ParsedConfiguration, locations: [FieldLocation]) {
        guard source.count <= maximumBytes else { throw ConfigurationParseError(.inputTooLarge, at: .document) }
        guard let text = String(validating: source, as: UTF8.self) else {
            throw ConfigurationParseError(.invalidEncoding, at: .document)
        }
        let body = text.first == "\u{feff}" ? text.dropFirst() : text[...]
        let lines = try physicalLines(in: body)
        var scanner = ConfigurationScanner(collectingLocations: collectingLocations)
        let configuration = try scanner.parse(lines)
        return (configuration, scanner.locations)
    }

    private static func physicalLines(in text: Substring) throws -> [Substring] {
        let bytes = text.utf8
        var lines: [Substring] = []
        var start = bytes.startIndex
        var cursor = start
        while cursor != bytes.endIndex {
            let byte = bytes[cursor]
            guard byte != 0 else { throw ConfigurationParseError(.containsNUL, at: .line(lines.count + 1)) }
            if byte == 10 || byte == 13 {
                lines.append(text[start..<cursor])
                cursor = bytes.index(after: cursor)
                if byte == 13, cursor != bytes.endIndex, bytes[cursor] == 10 {
                    cursor = bytes.index(after: cursor)
                }
                start = cursor
            } else {
                cursor = bytes.index(after: cursor)
            }
        }
        lines.append(text[start..<cursor])
        return lines
    }
}

private struct ConfigurationScanner {
    typealias Diagnostic = ConfigurationParseError
    typealias Field = Diagnostic.Field

    enum Draft {
        case interface(InterfaceDraft), peer(PeerDraft)
        var section: Diagnostic.Section {
            switch self {
            case .interface: .interface
            case .peer(let draft): .peer(draft.index)
            }
        }
    }

    let collectingLocations: Bool
    var locations: [ConfigurationParser.FieldLocation] = []
    var current: Draft?
    var seenSingles = Set<Field>()
    var interfaceSeen = false
    var interface: WireGuardInterfaceConfiguration?
    var interfaceKeyLine = 1
    var peers: [PeerEntry] = []

    mutating func parse(_ lines: [Substring]) throws -> ParsedConfiguration {
        for (offset, source) in lines.enumerated() {
            let number = offset + 1
            let code = trimmed(source[..<(source.unicodeScalars.firstIndex(of: "#") ?? source.endIndex)])
            guard !code.isEmpty else { continue }
            if code.hasPrefix("[") {
                guard code.hasSuffix("]") else { throw failure(.invalidSyntax, line: number) }
                let header = code.utf8.allSatisfy { $0 < 128 } ? code.lowercased() : ""
                guard header == "[interface]" || header == "[peer]" else {
                    throw Diagnostic(.unsupportedSection, at: .line(number))
                }
                try finishSection()
                seenSingles.removeAll(keepingCapacity: true)
                if header == "[interface]" {
                    guard !interfaceSeen else { throw Diagnostic(.multipleInterfaces, at: .line(number), section: .interface) }
                    interfaceSeen = true
                    current = .interface(InterfaceDraft(headerLine: number))
                } else {
                    let index = peers.count + 1
                    guard index <= ConfigurationParser.maximumPeers else {
                        throw Diagnostic(.invalidPeerCount, at: .line(number), section: .peer(index))
                    }
                    current = .peer(PeerDraft(headerLine: number, index: index))
                }
            } else {
                try consume(code, line: number)
            }
        }
        try finishSection()
        guard let interface else { throw Diagnostic(.missingInterface, at: .document) }
        guard !peers.isEmpty else { throw Diagnostic(.invalidPeerCount, at: .document) }
        var publicKeys = Set<WireGuardPublicKey>()
        var prefixOwners: [IPNetworkPrefix: Int] = [:]
        for (offset, peer) in peers.enumerated() {
            let section = Diagnostic.Section.peer(offset + 1)
            guard publicKeys.insert(peer.configuration.publicKey).inserted else {
                throw Diagnostic(.duplicatePeerKey, at: .line(peer.publicKeyLine), section: section, field: .publicKey)
            }
            for entry in peer.networks {
                if let owner = prefixOwners[entry.value], owner != offset {
                    throw Diagnostic(.conflictingNetwork, at: .line(entry.line), section: section, field: .allowedIPs)
                }
                prefixOwners[entry.value] = offset
            }
        }
        let publicKey: WireGuardPublicKey
        do { publicKey = try interface.privateKey.publicKey() }
        catch { throw Diagnostic(.keyDerivationFailed, at: .line(interfaceKeyLine), section: .interface, field: .privateKey) }
        return ParsedConfiguration(interface: interface, peers: peers.map(\.configuration), publicKey: publicKey)
    }

    mutating func consume(_ code: Substring, line: Int) throws {
        guard let current, let separator = code.unicodeScalars.firstIndex(of: "=") else { throw failure(.invalidSyntax, line: line) }
        let name = trimmed(code[..<separator])
        guard !name.isEmpty else { throw failure(.invalidSyntax, line: line) }
        guard let field = Field.matching(name) else { throw failure(.unsupportedField, line: line) }
        let isInterface: Bool
        if case .interface = current { isInterface = true } else { isInterface = false }
        guard field.isInterface == isInterface else { throw failure(.unsupportedField, line: line, field: field) }
        if !field.isList, !seenSingles.insert(field).inserted { throw failure(.duplicateField, line: line, field: field) }
        let value = trimmed(code[code.unicodeScalars.index(after: separator)...])
        guard !value.isEmpty else { throw failure(.invalidValue, line: line, field: field) }
        do {
            switch current {
            case .interface(let draft):
                try draft.consume(field, value: value, line: line)
            case .peer(let draft):
                try draft.consume(field, value: value, line: line)
            }
        } catch {
            throw failure(.invalidValue, line: line, field: field)
        }
        if collectingLocations {
            let bytes = value.base.utf8
            for item in field.isList ? try list(value) : [value] {
                let start = bytes.distance(from: bytes.startIndex, to: item.startIndex)
                locations.append((current.section, field, start..<(start + item.utf8.count)))
            }
        }
    }

    mutating func finishSection() throws {
        switch current {
        case .interface(let draft):
            guard let key = draft.privateKey else {
                throw Diagnostic(.missingRequiredField, at: .line(draft.headerLine), section: .interface, field: .privateKey)
            }
            interface = WireGuardInterfaceConfiguration(privateKey: key, addresses: draft.addresses, dns: draft.dns,
                                                        listenPort: draft.listenPort, mtu: draft.mtu)
            interfaceKeyLine = draft.privateKeyLine ?? draft.headerLine
        case .peer(let draft):
            guard let key = draft.publicKey else {
                throw Diagnostic(.missingRequiredField, at: .line(draft.headerLine), section: .peer(draft.index), field: .publicKey)
            }
            let configuration = WireGuardPeerConfiguration(publicKey: key, presharedKey: draft.presharedKey,
                                                           allowedIPs: draft.networks.map(\.value), endpoint: draft.endpoint,
                                                           persistentKeepalive: draft.persistentKeepalive)
            peers.append(PeerEntry(configuration: configuration, publicKeyLine: draft.publicKeyLine ?? draft.headerLine,
                                   networks: draft.networks))
        case nil: break
        }
        current = nil
    }

    func failure(_ code: Diagnostic.Code, line: Int, field: Field? = nil) -> Diagnostic {
        Diagnostic(code, at: .line(line), section: current?.section, field: field)
    }
}

private final class InterfaceDraft {
    let headerLine: Int
    var privateKey: WireGuardPrivateKey?
    var privateKeyLine: Int?
    var addresses: [InterfaceAddress] = []
    var dns: [IPAddress] = []
    var listenPort: UInt16?
    var mtu: UInt16?
    private var parsedAddresses: [Substring: InterfaceAddress] = [:]
    private var parsedDNS: [Substring: IPAddress] = [:]

    init(headerLine: Int) { self.headerLine = headerLine }

    func consume(_ field: ConfigurationParseError.Field, value: Substring, line: Int) throws {
        switch field {
        case .privateKey:
            privateKey = try WireGuardPrivateKey(base64Encoded: String(value)); privateKeyLine = line
        case .address: addresses += try parsedList(value, cache: &parsedAddresses, parse: InterfaceAddress.init)
        case .dns: dns += try parsedList(value, cache: &parsedDNS, parse: IPAddress.init)
        case .listenPort: listenPort = try integer(value, field: field)
        case .mtu: mtu = try integer(value, field: field)
        default: preconditionFailure("Field does not belong to Interface")
        }
    }
}

private final class PeerDraft {
    let headerLine: Int
    let index: Int
    var publicKey: WireGuardPublicKey?
    var publicKeyLine: Int?
    var presharedKey: WireGuardPresharedKey?
    var networks: [LocatedNetwork] = []
    var endpoint: WireGuardEndpoint?
    var persistentKeepalive: UInt16?
    private var parsedNetworks: [Substring: IPNetworkPrefix] = [:]

    init(headerLine: Int, index: Int) {
        self.headerLine = headerLine
        self.index = index
    }

    func consume(_ field: ConfigurationParseError.Field, value: Substring, line: Int) throws {
        switch field {
        case .publicKey:
            publicKey = try WireGuardPublicKey(base64Encoded: String(value)); publicKeyLine = line
        case .presharedKey: presharedKey = try WireGuardPresharedKey(base64Encoded: String(value))
        case .allowedIPs:
            networks += try parsedList(value, cache: &parsedNetworks, parse: IPNetworkPrefix.init)
                .map { LocatedNetwork(value: $0, line: line) }
        case .endpoint: endpoint = try WireGuardEndpoint(String(value))
        case .persistentKeepalive: persistentKeepalive = try integer(value, field: field)
        default: preconditionFailure("Field does not belong to Peer")
        }
    }
}

private struct LocatedNetwork {
    let value: IPNetworkPrefix
    let line: Int
}

private struct PeerEntry {
    let configuration: WireGuardPeerConfiguration
    let publicKeyLine: Int
    let networks: [LocatedNetwork]
}

private enum FieldValueError: Error { case invalidValue }

private func trimmed(_ value: Substring) -> Substring {
    var result = value
    while result.first == " " || result.first == "\t" { result = result.dropFirst() }
    while result.last == " " || result.last == "\t" { result = result.dropLast() }
    return result
}

private func list(_ value: Substring) throws -> [Substring] {
    let items = value.split(separator: ",", omittingEmptySubsequences: false).map(trimmed)
    guard items.allSatisfy({ !$0.isEmpty }) else { throw FieldValueError.invalidValue }
    return items
}

/// List values are immutable. Reuse conversions within a section while preserving
/// every occurrence and its source order; the input byte limit bounds this cache.
private func parsedList<Value>(_ source: Substring, cache: inout [Substring: Value],
                               parse: (String) throws -> Value) throws -> [Value] {
    try list(source).map { token in
        if let value = cache[token] { return value }
        let value = try parse(String(token))
        cache[token] = value
        return value
    }
}

private func integer(_ value: Substring, field: ConfigurationParseError.Field) throws -> UInt16 {
    guard value.utf8.allSatisfy({ (48...57).contains($0) }), let number = UInt16(value), field != .mtu || number > 0 else {
        throw FieldValueError.invalidValue
    }
    return number
}
