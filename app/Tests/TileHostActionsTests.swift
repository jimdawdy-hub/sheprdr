#if canImport(CSheprdrRDP)
import AppKit
import Testing
@testable import SheprdrCompanion

@MainActor
private struct HostActionFixture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store: WorkspaceSettingsStore
    var executable: URL { directory.appendingPathComponent("operation") }
    var record: String {
        (try? String(contentsOf: executable.appendingPathExtension("record"), encoding: .utf8)) ?? ""
    }
    var operations: HostOperations {
        let wake = directory.appendingPathComponent("wake")
        return HostOperations(ssh: executable, scp: executable, terminal: executable, sendWake: { try $0.write(to: wake) })
    }

    init(_ script: String) throws {
        _ = NSApplication.shared
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        store = try WorkspaceSettingsStore(url: directory.appendingPathComponent("config.toml"))
        try Data(("#!/bin/sh\n" + script + "\n").utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }

    func wait(for condition: () -> Bool) async throws {
        for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        try #require(condition())
    }
}

@Test @MainActor func tileHostActionsPollOnlyVisibleOptedInSessionsEveryTenSeconds() async throws {
    let fixture = try HostActionFixture("""
    echo poll >> "$0.record"
    /bin/cat <<'SAMPLE'
    cpu  100 0 20 800 5 3 2 0
    cpu  120 0 26 860 15 5 4 0
    MemTotal: 8388608 kB
    MemAvailable: 3145728 kB
    44, 61, 1536, 16384
    SAMPLE
    """)
    defer { fixture.remove() }
    var settings = WorkspaceProfile(host: "127.0.0.1")
    settings.sshTarget = "guest@synthetic"
    let card = try NativeTileCard(tile: fixture.store.preview(profile: settings))
    let actions = TileHostActions(card: card, operations: fixture.operations)
    defer { actions.stop() }
    let target = DesktopInputTarget(id: card.tile.id, generation: 1, transport: .rdp)
    actions.update(profile: card.tile, target: target, visible: true, now: 0)
    settings.telemetry = true
    let profile = try fixture.store.preview(profile: settings)
    actions.update(profile: profile, target: nil, visible: true, now: 1)
    actions.update(profile: profile, target: target, visible: false, now: 2)
    try await Task.sleep(for: .milliseconds(100))
    #expect(fixture.record.isEmpty)
    for _ in 0..<4 { actions.update(profile: profile, target: target, visible: true, now: 3) }
    let labels = card.subviews.compactMap { $0 as? NSTextField }
    try await fixture.wait { labels.contains { $0.stringValue.contains("CPU 30%") } }
    let badge = try #require(labels.first { $0.stringValue.contains("CPU 30%") })
    #expect(badge.stringValue.contains("RAM 63%") && badge.stringValue.contains("GPU 44%"))
    let details = try #require(badge.toolTip)
    #expect(details.contains("RAM 5120 / 8192 MiB"))
    #expect(details.contains("GPU 44%") && details.contains("61 °C"))
    #expect(details.contains("VRAM 1536 / 16384 MiB"))
    actions.update(profile: profile, target: target, visible: true, now: 12.99)
    try await Task.sleep(for: .milliseconds(100))
    #expect(fixture.record == "poll\n")
    actions.update(profile: profile, target: target, visible: true, now: 13)
    try await fixture.wait { fixture.record == "poll\npoll\n" }
    actions.update(profile: profile, target: target, visible: false, now: 13.1)
    #expect(badge.stringValue.isEmpty && badge.toolTip == nil)
    actions.update(profile: profile, target: target, visible: false, now: 100)
    actions.update(profile: profile, target: target, visible: true, now: 101)
    try await fixture.wait { badge.stringValue.contains("CPU 30%") }
    #expect(fixture.record == "poll\npoll\npoll\n")
    actions.stop()
    #expect(badge.stringValue.isEmpty && badge.toolTip == nil)
}
#endif
