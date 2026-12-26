#if canImport(CSheprdrRDP)
import AppKit
import Testing
@testable import SheprdrCompanion

@MainActor
struct MeshInspectorTests {
    @Test func inspectorUpdatesWhileOpenAndRestartsExactlyOnce() throws {
        _ = NSApplication.shared
        let anchor = NSButton(title: "Healthy", target: nil, action: nil)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 120, height: 44),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = anchor
        window.orderFront(nil)
        defer { window.close() }

        var restarts = 0
        let inspector = MeshInspector()
        defer { inspector.close() }
        var roster = CotalRoster(connected: true, availability: .current,
                                 lastSnapshotAt: Date(timeIntervalSince1970: 1_767_225_600.123))
        inspector.show(roster: roster, space: "lab", relativeTo: anchor) { restarts += 1 }
        try #require(inspector.popover.isShown)
        let content = try #require(inspector.popover.contentViewController?.view)
        func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }
        func text() -> String {
            views(content).compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: " ")
        }
        #expect(text().contains("Healthy"))
        #expect(text().contains("lab"))
        #expect(text().contains("2026-01-01T00:00:00.123Z"))
        roster.warningReported = true
        inspector.update(roster: roster, space: "lab")
        #expect(text().contains("Degraded") && text().contains("warning"))
        roster.availability = .stale
        roster.issue = .oversizedRecord(2048)
        inspector.update(roster: roster, space: "lab")
        #expect(text().contains("2048 bytes") && text().contains("stale"))
        roster.connected = false
        roster.issue = .watchExited(23)
        inspector.update(roster: roster, space: "lab")
        #expect(text().contains("Disconnected") && text().contains("23"))
        let restart = try #require(views(content).compactMap { $0 as? NSButton }.first { $0.title == "Restart Watch" })
        restart.performClick(nil)
        #expect(!inspector.popover.isShown)
        #expect(restarts == 1)
        restart.performClick(nil)
        #expect(restarts == 1)

        roster.issue = .launchFailed
        inspector.show(roster: roster, space: String(repeating: "s", count: 100), relativeTo: anchor) { restarts += 1 }
        content.layoutSubtreeIfNeeded()
        #expect(text().contains("Settings → Integrations"))
        for view in views(content) where view is NSTextField || view is NSButton {
            let frame = content.convert(view.bounds, from: view)
            #expect(frame.width > 0 && frame.height > 0)
            #expect(content.bounds.contains(frame), "Frame \(frame) exceeds popover bounds \(content.bounds)")
        }
        inspector.popover.performClose(nil)
        restart.performClick(nil)
        #expect(restarts == 1)
    }
}
#endif
