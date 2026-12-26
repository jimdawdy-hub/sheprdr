import Foundation
import Network

enum DiscoveryService: String, Equatable, Sendable {
    case rdp
    case sunshine

    var label: String {
        switch self {
        case .rdp: return "RDP"
        case .sunshine: return "Sunshine"
        }
    }
}

struct DiscoveryCandidate: Equatable, Identifiable, Sendable {
    var id: String { address }
    let address: String
    var name: String?
    let rdpSecurityAccepted: Bool?
    let sunshineDetected: Bool

    var services: [DiscoveryService] {
        [(rdpSecurityAccepted != nil, DiscoveryService.rdp), (sunshineDetected, .sunshine)]
            .compactMap { $0.0 ? $0.1 : nil }
    }
}

enum DiscoveryScope: Sendable {
    case local(DiscoveryNetwork)
    case tailnet
}

enum DiscoveryError: LocalizedError, Equatable {
    case invalidAddress
    case invalidPort
    case tailnetClientMissing
    case tailnetUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidAddress: return "Enter an IP address or DNS hostname."
        case .invalidPort: return "Enter an RDP port from 1 through 65535."
        case .tailnetClientMissing: return "The Tailscale client could not be found on this Mac."
        case .tailnetUnavailable: return "Could not read the peer list. Check that Tailscale is connected on this Mac."
        }
    }
}

enum DesktopDiscovery {
    static var hasTailnetClient: Bool { DiscoveryTailnet.executable != nil }

    static func localAddresses() -> [String] { DiscoveryInterfaces.localAddresses() }

    static func localNetworks() -> [DiscoveryNetwork] { DiscoveryInterfaces.localNetworks() }

    static func scan(_ scope: DiscoveryScope) async throws -> [DiscoveryCandidate] {
        try Task.checkCancellation()
        let targets: [DiscoveryTarget]
        switch scope {
        case let .local(network):
            targets = network.addresses.map { DiscoveryTarget(address: $0, name: nil) }
        case .tailnet:
            let status = try await DiscoveryTailnet.status()
            targets = try tailnetTargets(status)
        }
        try Task.checkCancellation()

        return try await withThrowingTaskGroup(of: DiscoveryCandidate?.self) { group in
            var pending = targets.makeIterator()
            for target in targets.prefix(32) {
                _ = pending.next()
                group.addTask { try await scanTarget(target, scope: scope) }
            }
            var candidates: [DiscoveryCandidate] = []
            while let result = try await group.next() {
                try Task.checkCancellation()
                if let result { candidates.append(result) }
                if let target = pending.next() {
                    group.addTask { try await scanTarget(target, scope: scope) }
                }
            }
            return candidates.sorted { $0.address.compare($1.address, options: .numeric) == .orderedAscending }
        }
    }

    private static func scanTarget(_ target: DiscoveryTarget, scope: DiscoveryScope) async throws -> DiscoveryCandidate? {
        var candidate = try await probe(target, rdpPort: 3389, sunshinePort: 47989, timeout: 1.25)
        guard !candidate.services.isEmpty else { return nil }
        if case let .local(network) = scope {
            candidate.name = await DiscoveryLocalName.lookup(candidate.address, interface: network.interface)
        }
        return candidate
    }

    static func test(address: String, rdpPort: Int = 3389, sunshinePort: UInt16 = 47989) async throws -> DiscoveryCandidate {
        guard let host = normalizedAddress(address) else { throw DiscoveryError.invalidAddress }
        guard let port = UInt16(exactly: rdpPort), port != 0, sunshinePort != 0 else { throw DiscoveryError.invalidPort }
        return try await probe(DiscoveryTarget(address: host, name: nil), rdpPort: port, sunshinePort: sunshinePort, timeout: 3)
    }

    static func normalizedAddress(_ input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let ip = IPv6Address(text) { return ip.debugDescription }
        if text.hasPrefix("["), text.hasSuffix("]"),
           let ip = IPv6Address(String(text.dropFirst().dropLast())) {
            return ip.debugDescription
        }
        let hostname = text.hasSuffix(".") ? String(text.dropLast()) : text
        guard !hostname.isEmpty, hostname.utf8.count <= 253, hostname.split(separator: ".", omittingEmptySubsequences: false)
            .allSatisfy({ $0.range(of: #"\A[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\z"#, options: .regularExpression) != nil })
        else { return nil }
        return text
    }

    static func urlHost(_ host: String) -> String {
        IPv6Address(host) == nil ? host : "[\(host)]"
    }

    private static func probe(
        _ target: DiscoveryTarget, rdpPort: UInt16, sunshinePort: UInt16, timeout: TimeInterval
    ) async throws -> DiscoveryCandidate {
        try Task.checkCancellation()
        async let rdp = DiscoveryRDPProbe(host: target.address, port: rdpPort).verify(timeout: timeout)
        async let sunshine = DiscoverySunshineProbe.verify(host: target.address, port: sunshinePort, timeout: timeout)
        let (rdpSecurityAccepted, sunshineDetected) = await (rdp, sunshine)
        try Task.checkCancellation()
        return DiscoveryCandidate(
            address: target.address, name: target.name,
            rdpSecurityAccepted: rdpSecurityAccepted, sunshineDetected: sunshineDetected
        )
    }

    static func tailnetTargets(_ status: Data) throws -> [DiscoveryTarget] {
        try DiscoveryTailnet.targets(from: status)
    }
}

struct DiscoveryTarget: Sendable {
    let address: String
    let name: String?
}
