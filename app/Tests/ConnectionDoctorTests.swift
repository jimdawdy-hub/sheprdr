import AppKit
import Network
import Testing
@testable import SheprdrCompanion

@Test func connectionDoctorReportsTheMatchingTailscalePathOnly() throws {
    let data = Data("""
    {"BackendState":"Running","Peer":{
      "a":{"HostName":"imac","DNSName":"studio.tail.ts.net.","TailscaleIPs":["100.64.0.9"],
           "Online":true,"Active":true,"CurAddr":"198.51.100.1:1234","Relay":"nyc"},
      "b":{"HostName":"guest","TailscaleIPs":["100.64.0.2"],"Online":true,"Active":true,"Relay":"lhr"},
      "c":{"HostName":"offline","TailscaleIPs":["100.64.0.3"],"Online":false,"Relay":"lhr"},
      "d":{"HostName":"idle","TailscaleIPs":["100.64.0.4"],"Online":true,"Active":false,"Relay":"lhr"}
    }}
    """.utf8)
    #expect(try DiscoveryTailnet.path(to: "Studio.tail.ts.net", from: data) == "Direct")
    #expect(try DiscoveryTailnet.path(to: "studio", from: data) == "Direct")
    #expect(try DiscoveryTailnet.path(to: "100.64.0.2", from: data) == "Relayed")
    #expect(try DiscoveryTailnet.path(to: "offline", from: data) == "Peer offline")
    #expect(try DiscoveryTailnet.path(to: "idle", from: data) == "Online, no active path")
    #expect(try DiscoveryTailnet.path(to: "guest.example.org", from: data) == nil)
    #expect(try DiscoveryTailnet.path(to: "198.51.100.1", from: data) == nil)
}

@Test func connectionDoctorDistinguishesARefusedPortFromAnOpenPortOnTheSameHost() async throws {
    let port: UInt16
    do {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        try #require(fd >= 0)
        defer { close(fd) }
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_len = UInt8(length)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0
            }
        }
        try #require(bound)
        port = UInt16(bigEndian: address.sin_port)
        try #require(listen(fd, 1) == 0)
        #expect(await ConnectionProbe.tcp(host: "127.0.0.1", port: port) == .open)
    }
    #expect(await ConnectionProbe.tcp(host: "127.0.0.1", port: port) == .refused)
}

@Test func connectionDoctorSendsAnICMPEchoOnlyToAValidHost() async {
    #expect(await ConnectionProbe.ping(host: "127.0.0.1"))
    #expect(await !ConnectionProbe.ping(host: "-f"))
    #expect(await !ConnectionProbe.ping(host: "127.0.0.1; echo bad"))
}

@Test func connectionDoctorExplainsTheProfilePortEvenWhenICMPIsBlocked() {
    let result = ConnectionProbe.Report(ping: false, rdp: .refused, sunshine: .open, ssh: .timedOut, path: "Direct")
    let text = result.description(kind: .rdp, rdpPort: 3390)
    #expect(text.contains("RDP 3390"))
    #expect(text.contains("Connection refused"))
    #expect(text.contains("Start the RDP service"))
    #expect(text.contains("ICMP") && text.contains("blocked"))
    #expect(text.contains("Sunshine 47989") && text.contains("SSH 22"))
    #expect(text.contains("Tailscale") && text.contains("Direct"))
    #expect(result.description(kind: .moonlight, rdpPort: 3389).contains("Sunshine port is open"))
}

private func diagnosticTile(certificate: Bool = false) throws -> WorkspaceConfig.Tile {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store = try WorkspaceSettingsStore(url: url)
    var profile = WorkspaceProfile(host: "127.0.0.1")
    profile.port = 43389
    if certificate { profile.certificateSHA256 = String(repeating: "12", count: 32) }
    return try store.preview(profile: profile)
}

@Test func connectionDoctorChecksOnlyTheProfileHostAndSupportsCancellation() async throws {
    let tile = try diagnosticTile()
    let result = try await ConnectionProbe.report(for: tile)
    #expect(result.contains("RDP 43389"))
    #expect(result.contains("Sunshine 47989"))
    #expect(result.contains("SSH 22"))
    #expect(result.contains("Not a Tailscale address"))
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await ConnectionProbe.report(for: tile)
    }
    await #expect(throws: CancellationError.self) { _ = try await task.value }
}

@Test @MainActor func connectionDoctorOffersOnlyActionsThatApplyToThisProfile() throws {
    _ = NSApplication.shared
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    for pinned in [false, true] {
        var actions: [String] = []
        let controller = ConnectionDoctor(for: try diagnosticTile(certificate: pinned), reason: "Sign-in failed.",
            retry: { actions.append("retry") }, edit: { actions.append("edit") },
            forgetCertificate: { actions.append("forget") })
        let views = descendants(controller.view)
        let labels = views.compactMap { ($0 as? NSTextField)?.stringValue }
        #expect(labels.contains("Sign-in failed."))
        #expect(labels.contains("127.0.0.1"))
        let buttons = views.compactMap { $0 as? NSButton }
        for title in ["Retry", "Edit Profile"] {
            try #require(buttons.first { $0.title == title }).performClick(nil)
        }
        let forget = buttons.first { $0.title == "Forget Certificate" }
        #expect((forget != nil) == pinned)
        forget?.performClick(nil)
        #expect(actions == (pinned ? ["retry", "edit", "forget"] : ["retry", "edit"]))
    }
}

@Test(.enabled(if: CGSessionCopyCurrentDictionary() != nil, "Requires a graphical login."))
@MainActor func connectionDoctorClosesItsPopoverBeforeRetrying() throws {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSRect(x: 120, y: 300, width: 240, height: 180),
                          styleMask: [.titled], backing: .buffered, defer: false)
    defer { window.orderOut(nil) }
    window.orderFront(nil)
    let anchor = try #require(window.contentView)
    var closedBeforeRetry = false
    weak var presented: NSPopover?
    let popover = ConnectionDoctor.show(for: try diagnosticTile(), reason: "Disconnected.", relativeTo: anchor,
        retry: { closedBeforeRetry = presented?.isShown == false }, edit: {}, forgetCertificate: {})
    presented = popover
    defer { popover.close() }
    try #require(popover.isShown)
    let panel = try #require(popover.contentViewController?.view)
    let buttons = panel.subviews.flatMap(\.subviews).compactMap { $0 as? NSButton }
    try #require(buttons.first { $0.title == "Retry" }).performClick(nil)
    #expect(closedBeforeRetry)
}
