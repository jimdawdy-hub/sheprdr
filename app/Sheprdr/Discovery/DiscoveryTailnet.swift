import Foundation
import Network

enum DiscoveryTailnet {
    static var executable: URL? {
        [
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
            "/opt/homebrew/bin/tailscale",
            "/usr/local/bin/tailscale",
            "/usr/bin/tailscale",
        ].first { FileManager.default.isExecutableFile(atPath: $0) }.map(URL.init(fileURLWithPath:))
    }

    static func status(executable: URL? = DiscoveryTailnet.executable,
                       notifications: NotificationCenter = .default) async throws -> Data {
        try Task.checkCancellation()
        guard let executable else { throw DiscoveryError.tailnetClientMissing }
        var environment = ProcessInfo.processInfo.environment
        environment["TAILSCALE_BE_CLI"] = "1"
        do {
            return try await HostCommand.diagnostic(executable, arguments: ["status", "--json"], timeout: .seconds(5),
                                                    notifications: notifications, captureLimit: 8 * 1024 * 1024,
                                                    environment: environment)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw DiscoveryError.tailnetUnavailable
        }
    }

    private static func peers(from data: Data) throws -> [String: Status.Peer] {
        guard let status = try? JSONDecoder().decode(Status.self, from: data),
              status.backendState == "Running" else { throw DiscoveryError.tailnetUnavailable }
        return status.peers ?? [:]
    }

    static func path(to host: String, from data: Data) throws -> String? {
        let target = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let ipv4 = IPv4Address(target)
        let ipv6 = IPv6Address(target)
        let matches = try peers(from: data).values.filter { peer in
            if ipv4 != nil { return peer.addresses?.contains(target) == true }
            if let ipv6 { return peer.addresses?.contains { IPv6Address($0) == ipv6 } == true }
            let dns = peer.dnsName?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let short = dns?.split(separator: ".").first.map(String.init)
            return peer.hostname?.lowercased() == target || dns == target || short == target
        }
        guard matches.count == 1, let peer = matches.first else { return nil }
        guard let online = peer.online else { return "Peer status unknown" }
        guard online else { return "Peer offline" }
        guard peer.active == true else { return "Online, no active path" }
        if peer.currentAddress?.isEmpty == false { return "Direct" }
        if peer.relay?.isEmpty == false { return "Relayed" }
        return "Online, route unknown"
    }

    static func targets(from data: Data) throws -> [DiscoveryTarget] {
        var seen: Set<String> = []
        return try peers(from: data).sorted { $0.key < $1.key }.compactMap { _, peer in
            let addresses = peer.addresses ?? []
            guard let address = addresses.first(where: isTailnetIPv4) ?? addresses.first(where: isTailnetIPv6),
                  let host = DesktopDiscovery.normalizedAddress(address), seen.insert(host).inserted
            else { return nil }
            let dns = peer.dnsName.flatMap(DesktopDiscovery.normalizedAddress)
            let name = [dns, peer.hostname].compactMap { raw -> String? in
                guard let raw else { return nil }
                let label = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: ".")))
                guard !label.isEmpty, label.utf8.count <= 253, label.rangeOfCharacter(from: .controlCharacters) == nil,
                      IPv4Address(label) == nil, IPv6Address(label) == nil else { return nil }
                return label
            }.first
            return DiscoveryTarget(address: host, name: name)
        }
    }

    static func isTailnetAddress(_ address: String) -> Bool {
        isTailnetIPv4(address) || isTailnetIPv6(address)
    }

    private static func isTailnetIPv4(_ address: String) -> Bool {
        guard let octets = IPv4Address(address)?.rawValue else { return false }
        return octets[0] == 100 && (64...127).contains(octets[1])
    }

    private static func isTailnetIPv6(_ address: String) -> Bool {
        guard let bytes = IPv6Address(address)?.rawValue else { return false }
        return bytes.prefix(6).elementsEqual([0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0])
    }

    private struct Status: Decodable {
        let backendState: String
        let peers: [String: Peer]?

        enum CodingKeys: String, CodingKey {
            case backendState = "BackendState"
            case peers = "Peer"
        }

        struct Peer: Decodable {
            let hostname: String?
            let dnsName: String?
            let addresses: [String]?
            let online: Bool?
            let active: Bool?
            let currentAddress: String?
            let relay: String?

            enum CodingKeys: String, CodingKey {
                case hostname = "HostName"
                case dnsName = "DNSName"
                case addresses = "TailscaleIPs"
                case online = "Online"
                case active = "Active"
                case currentAddress = "CurAddr"
                case relay = "Relay"
            }
        }
    }
}
