import Foundation
import Network
import dnssd

enum DiscoveryLocalName {
    static func query(for address: String) -> String? {
        guard let ip = IPv4Address(address) else { return nil }
        return ip.rawValue.reversed().map(String.init).joined(separator: ".") + ".in-addr.arpa."
    }

    private final class Reply {
        let names = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    @MainActor
    static func lookup(_ address: String, interface: String) async -> String? {
        let index = if_nametoindex(interface)
        guard !Task.isCancelled, index != 0, let name = query(for: address) else { return nil }
        let reply = Reply()
        var service: DNSServiceRef?
        let result = DNSServiceQueryRecord(
            &service, DNSServiceFlags(kDNSServiceFlagsForceMulticast), index, name,
            UInt16(kDNSServiceType_PTR), UInt16(kDNSServiceClass_IN),
            { _, flags, _, error, _, _, _, length, bytes, _, context in
                guard error == 0, flags & DNSServiceFlags(kDNSServiceFlagsAdd) != 0, let bytes, let context,
                      let label = DiscoveryLocalName.parse(Data(bytes: bytes, count: Int(length))) else { return }
                Unmanaged<Reply>.fromOpaque(context).takeUnretainedValue().names.continuation.yield(label)
            }, Unmanaged.passUnretained(reply).toOpaque()
        )
        guard result == 0, let service else { return nil }
        defer {
            DNSServiceRefDeallocate(service)
            withExtendedLifetime(reply) { reply.names.continuation.finish() }
        }
        guard DNSServiceSetDispatchQueue(service, .main) == 0 else { return nil }
        let timeout = Task {
            try await Task.sleep(for: .milliseconds(700))
            reply.names.continuation.finish()
        }
        defer { timeout.cancel() }
        for await label in reply.names.stream { return label }
        return nil
    }

    static func parse(_ record: Data) -> String? {
        guard record.count <= 255 else { return nil }
        var bytes = record
        var labels: [String] = []
        while let length = bytes.popFirst() {
            if length == 0 {
                guard bytes.isEmpty, labels.count > 1, labels.last?.lowercased() == "local" else { return nil }
                return DesktopDiscovery.normalizedAddress(labels.joined(separator: "."))
            }
            guard length <= 63, bytes.count >= length,
                  let label = String(bytes: bytes.prefix(Int(length)), encoding: .ascii),
                  !label.contains(".") else { return nil }
            labels.append(label)
            bytes = bytes.dropFirst(Int(length))
        }
        return nil
    }
}
