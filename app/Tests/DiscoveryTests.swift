import Foundation
import Network
import Testing
@testable import SheprdrCompanion

private let rdpReply = Data([
    3, 0, 0, 19, 14, 0xd0, 0, 0, 0x12, 0x34, 0,
    2, 0, 8, 0, 1, 0, 0, 0,
])

private let sunshineReply = """
<root status_code="200">
<uniqueid>loopback-test</uniqueid><PairStatus>0</PairStatus>
<appversion>7.1.431.-1</appversion><state>SUNSHINE_SERVER_FREE</state><currentgame>0</currentgame>
</root>
"""

@Test func discoveryDetectsBothProtocolsFromLoopbackResponses() async throws {
    let rdp = try await serveLoopback { request in
        request.first == 3 ? rdpReply : Data()
    }
    defer { rdp.cancel() }
    let sunshine = try await serveLoopback { request in
        guard String(decoding: request, as: UTF8.self).hasPrefix("GET /serverinfo?") else { return Data() }
        return httpReply(sunshineReply)
    }
    defer { sunshine.cancel() }
    let result = try await DesktopDiscovery.test(
        address: "127.0.0.1", rdpPort: Int(rdp.port!.rawValue), sunshinePort: sunshine.port!.rawValue
    )
    #expect(result.address == "127.0.0.1")
    #expect(result.services == [.rdp, .sunshine])
    #expect(result.rdpSecurityAccepted == true)
}

@Test func discoveryReportsARefusedRDPSecurityNegotiation() async throws {
    var response = rdpReply
    response[11] = 3
    response[15] = 7
    let failure = response
    let listener = try await serveLoopback { _ in failure }
    defer { listener.cancel() }
    let port = listener.port!.rawValue
    let result = try await DesktopDiscovery.test(address: "127.0.0.1", rdpPort: Int(port), sunshinePort: port)
    #expect(result.services == [.rdp])
    #expect(result.rdpSecurityAccepted == false)
}

@Test func discoveryDoesNotFollowSunshineProbeRedirects() async throws {
    let sunshine = try await serveLoopback { _ in httpReply(sunshineReply) }
    defer { sunshine.cancel() }
    let redirect = Data("HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:\(sunshine.port!.rawValue)/serverinfo\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
    let listener = try await serveLoopback { _ in redirect }
    defer { listener.cancel() }
    let port = listener.port!.rawValue
    let result = try await DesktopDiscovery.test(address: "127.0.0.1", rdpPort: Int(port), sunshinePort: port)
    #expect(result.services.isEmpty)
}

@Test func discoveryRejectsOpenPortsWithoutMatchingProtocolResponses() async throws {
    let unrelated = try await serveLoopback { _ in httpReply("<html>Other service</html>") }
    defer { unrelated.cancel() }
    let port = unrelated.port!.rawValue
    let result = try await DesktopDiscovery.test(address: "127.0.0.1", rdpPort: Int(port), sunshinePort: port)
    #expect(result.services.isEmpty)
}

@Test func discoveryRejectsURLAsAnAddress() async throws {
    await #expect(throws: DiscoveryError.invalidAddress) {
        _ = try await DesktopDiscovery.test(address: "http://user:password@localhost:3389/path")
    }
}

@Test func discoveryLocalNetworkEnumeratesOnlyItsOwnUsableIPv4Hosts() throws {
    let network = try #require(DiscoveryNetwork(interface: "en0", address: "192.168.4.18", netmask: "255.255.255.248"))
    #expect(network.addresses == ["192.168.4.17", "192.168.4.19", "192.168.4.20", "192.168.4.21", "192.168.4.22"])
    #expect(network.label.contains("192.168.4.16/29"))
    #expect(DiscoveryNetwork(interface: "en0", address: "192.168.4.18", netmask: "255.0.255.0") == nil)
}

@Test func discoveryNetworkIncludesAllFourSegmentsOfSlash22() throws {
    let network = try #require(DiscoveryNetwork(interface: "en0", address: "192.168.5.18", netmask: "255.255.252.0"))
    #expect(network.addresses.count == 1021)
    #expect(network.addresses.first == "192.168.4.1")
    #expect(network.addresses.last == "192.168.7.254")
    #expect(network.label == "192.168.4.0/22 (en0)")
}

@Test func discoveryCancelsAConnectionTest() async throws {
    let task = Task {
        try await DesktopDiscovery.test(address: "127.0.0.1")
    }
    task.cancel()
    await #expect(throws: CancellationError.self) { _ = try await task.value }
}

@Test func discoveryTailnetUsesOnlyListedPeerAddresses() throws {
    let status = Data("""
    {"BackendState":"Running","Self":{"TailscaleIPs":["100.64.0.1"]},"Peer":{
      "first":{"HostName":"example","TailscaleIPs":["100.64.0.2","fd7a:115c:a1e0::2"],"AllowedIPs":["10.0.0.0/8"]},
      "second":{"DNSName":"second.example.ts.net.","TailscaleIPs":["fd7a:115c:a1e0::3"]},
      "third":{"HostName":"noip","TailscaleIPs":["10.4.0.1","not-an-address"]}
    }}
    """.utf8)
    let peers = try DesktopDiscovery.tailnetTargets(status)
    #expect(peers.map(\.address) == ["100.64.0.2", "fd7a:115c:a1e0::3"])
    #expect(peers.map(\.name) == ["example", "second.example.ts.net"])
    #expect(throws: DiscoveryError.tailnetUnavailable) {
        _ = try DesktopDiscovery.tailnetTargets(Data(#"{"BackendState":"Stopped"}"#.utf8))
    }
}

private func httpReply(_ body: String) -> Data {
    Data("HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8)
}

private func serveLoopback(_ reply: @escaping (Data) -> Data) async throws -> NWListener {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    let listener = try NWListener(using: parameters)
    let queue = DispatchQueue(label: "org.sheprdr.test.discovery")
    listener.newConnectionHandler = { connection in
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 19, maximumLength: 4096) { data, _, _, _ in
            guard let data else { connection.cancel(); return }
            connection.send(content: reply(data), completion: .contentProcessed { _ in connection.cancel() })
        }
    }
    return try await withCheckedThrowingContinuation { continuation in
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                listener.stateUpdateHandler = nil
                continuation.resume(returning: listener)
            case let .failed(error):
                listener.stateUpdateHandler = nil
                continuation.resume(throwing: error)
            default:
                break
            }
        }
        listener.start(queue: queue)
    }
}

@Test func macIdentityPrefersLANEvenWithATailnetDefaultRoute() {
    let tail = "100.68.1.1", lan = "192.168.4.58"
    #expect(DiscoveryInterfaces.preferredAddress(primary: tail, addresses: [tail, lan]) == lan)
    #expect(DiscoveryInterfaces.preferredAddress(primary: nil, addresses: [tail]) == tail)
    #expect(DiscoveryInterfaces.preferredAddress(primary: nil, addresses: []) == nil)
}
