import Foundation
import Testing
@testable import SheprdrCompanion

@Test func discoveryPrefersMagicDNSLabelsWithoutChangingTheEndpoint() throws {
    let status = Data("""
    {"BackendState":"Running","Peer":{
      "first":{"HostName":"100.64.0.2","DNSName":"studio.example.ts.net.","TailscaleIPs":["100.64.0.2"]},
      "second":{"HostName":"  ","DNSName":"192.168.1.9","TailscaleIPs":["100.64.0.3"]}
    }}
    """.utf8)
    let targets = try DesktopDiscovery.tailnetTargets(status)
    #expect(targets.map(\.address) == ["100.64.0.2", "100.64.0.3"])
    #expect(targets.map(\.name) == ["studio.example.ts.net", nil])
}

@Test func discoveryAcceptsOnlyCompleteLocalNamesFromMulticastPTRRecords() {
    let record = Data("\u{6}studio\u{5}local\0".utf8)
    #expect(DiscoveryLocalName.parse(record) == "studio.local")
    #expect(DiscoveryLocalName.parse(record.dropLast()) == nil)
    #expect(DiscoveryLocalName.parse(Data("\u{6}studio\u{3}com\0".utf8)) == nil)
    #expect(DiscoveryLocalName.parse(Data([0xc0, 0])) == nil)
}

@Test func discoveryRequestsAPTRRecordOnlyForAnIPv4ScanHit() async {
    #expect(DiscoveryLocalName.query(for: "192.168.4.6") == "6.4.168.192.in-addr.arpa.")
    #expect(DiscoveryLocalName.query(for: "guest.local") == nil)
    #expect(await DiscoveryLocalName.lookup("192.168.4.6", interface: "nosuchif0") == nil)
}

@Test func discoveryKeepsAHumanHostLabelWhenMagicDNSIsMissing() throws {
    let status = Data("""
    {"BackendState":"Running","Peer":{
      "first":{"HostName":"My Workstation","TailscaleIPs":["100.64.0.2"]}
    }}
    """.utf8)
    #expect(try DesktopDiscovery.tailnetTargets(status).first?.name == "My Workstation")
}
