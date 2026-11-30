import Darwin
import Foundation
import Network

struct DiscoveryNetwork: Hashable, Identifiable, Sendable {
    let interface: String
    private let local: UInt32
    private let start: UInt32
    private let end: UInt32
    private let prefix: Int
    private let isSegment: Bool

    init?(interface: String, address: String, netmask: String) {
        guard let local = Self.ipv4Number(address), let mask = Self.ipv4Number(netmask) else { return nil }
        let interfacePrefix = (~mask).leadingZeroBitCount
        guard interfacePrefix > 0, interfacePrefix <= 30, UInt32.max << (32 - interfacePrefix) == mask else { return nil }
        self.interface = interface
        self.local = local
        prefix = max(interfacePrefix, 22)
        isSegment = interfacePrefix < prefix
        let scanMask = UInt32.max << (32 - prefix)
        start = local & scanMask
        end = start | ~scanMask
    }

    var id: String { "\(interface):\(start)/\(prefix)" }
    var label: String {
        let segment = isSegment ? ", local segment" : ""
        return "\(Self.ipv4String(start))/\(prefix) (\(interface)\(segment))"
    }

    var addresses: [String] { ((start + 1)..<end).filter { $0 != local }.map(Self.ipv4String) }

    private static func ipv4Number(_ address: String) -> UInt32? {
        guard let address = IPv4Address(address) else { return nil }
        return address.rawValue.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    private static func ipv4String(_ address: UInt32) -> String {
        [24, 16, 8, 0].map { String((address >> $0) & 255) }.joined(separator: ".")
    }
}

enum DiscoveryInterfaces {
    private struct Interface {
        let name: String
        let address: String
        let family: Int32
        let netmask: String?
        let flags: UInt32
    }

    static func localNetworks() -> [DiscoveryNetwork] {
        var seen: Set<String> = []
        return activeInterfaces().compactMap { item in
            guard item.family == AF_INET, item.flags & UInt32(IFF_BROADCAST) != 0,
                  !item.address.hasPrefix("169.254."), let mask = item.netmask,
                  let scope = DiscoveryNetwork(interface: item.name, address: item.address, netmask: mask),
                  seen.insert(scope.id).inserted else { return nil }
            return scope
        }.sorted { $0.label < $1.label }
    }

    static func preferredAddress(primary: String?, addresses: [String]) -> String? {
        if let primary, !DiscoveryTailnet.isTailnetAddress(primary) { return primary }
        return addresses.first { !DiscoveryTailnet.isTailnetAddress($0) } ?? primary ?? addresses.first
    }

    static func localAddresses() -> [String] {
        let interfaces = activeInterfaces()
        let ordered = interfaces.filter { $0.family == AF_INET } + interfaces.filter { $0.family == AF_INET6 }
        var seen: Set<String> = []
        return ordered.map(\.address).filter { seen.insert($0).inserted }
    }

    private static func activeInterfaces() -> [Interface] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return [] }
        defer { freeifaddrs(first) }
        var interfaces: [Interface] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let entry = current.pointee
            cursor = entry.ifa_next
            let required = UInt32(IFF_UP | IFF_RUNNING)
            guard entry.ifa_flags & required == required, entry.ifa_flags & UInt32(IFF_LOOPBACK) == 0,
                  let address = entry.ifa_addr, let text = numericAddress(address) else { continue }
            let netmask: UnsafeMutablePointer<sockaddr>? = entry.ifa_netmask
            interfaces.append(Interface(
                name: String(cString: entry.ifa_name), address: text, family: Int32(address.pointee.sa_family),
                netmask: netmask.flatMap { numericAddress(UnsafePointer($0)) }, flags: entry.ifa_flags
            ))
        }
        return interfaces
    }

    private static func numericAddress(_ address: UnsafePointer<sockaddr>) -> String? {
        let family = Int32(address.pointee.sa_family)
        guard family == AF_INET || family == AF_INET6 else { return nil }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0
        else { return nil }
        return String(cString: host)
    }
}
