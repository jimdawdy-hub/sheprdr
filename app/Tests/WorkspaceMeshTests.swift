#if canImport(CSheprdrRDP)
import AppKit
import Darwin
import Testing
@testable import SheprdrCompanion

@MainActor @Suite(.serialized)
struct WorkspaceMeshTests {
    private struct Fixture {
        let executable = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var marker: URL { executable.appendingPathExtension("runs") }

        static let snapshot = #"""
            printf '{"schemaVersion":1,"stream":"watch","type":"snapshot","target":{"space":"%s"},"data":{"filter":"roster","connection":{"connected":true},"agents":[{"id":"%s","name":"Live\\nAgent"}]}}\n' "$3" "$$"
            exec /bin/sleep 15
            """#

        init(script: String = Fixture.snapshot) throws {
            let source = "#!/bin/sh\necho \"$$ $3\" >> \"$0.runs\"\n" + script + "\n"
            try Data(source.utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        }

        func remove() {
            try? FileManager.default.removeItem(at: executable)
            try? FileManager.default.removeItem(at: marker)
        }

        func config(enabled: Bool, space: String = "main", assignments: String = "") throws -> WorkspaceConfig.Cotal {
            let source = WorkspaceSettingsStore.starter
                .replacingOccurrences(of: "enabled = false", with: "enabled = \(enabled)")
                .replacingOccurrences(of: "~/.local/bin/cotal", with: executable.path)
                .replacingOccurrences(of: "space = \"main\"", with: "space = \"\(space)\"")
                .replacingOccurrences(of: "[cotal.agent_tiles]", with: "[cotal.agent_tiles]\n\(assignments)") + """

                [[tiles]]
                id = "desk"
                kind = "rdp"
                label = "Desktop"
                host = "desktop.test"
                port = 3389
                width = 1280
                height = 800
                """
            let config = try WorkspaceConfig.load(Data(source.utf8)).cotal
            try #require(config.executable.path == executable.path)
            return config
        }
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try #require(condition())
    }

    private final class PopoverObserver: NSObject {
        var popover: NSPopover?
        @objc func opening(_ notification: Notification) { popover = notification.object as? NSPopover }
    }

    @Test func inspectorShowsLiveUpdatesRestartsAndClosesWhenDisabled() async throws {
        _ = NSApplication.shared
        let fixture = try Fixture(script: "while [ ! -f \"$0.ready\" ]; do /bin/sleep 0.025; done\n" + Fixture.snapshot)
        let ready = fixture.executable.appendingPathExtension("ready")
        defer {
            fixture.remove()
            try? FileManager.default.removeItem(at: ready)
        }
        let button = NSButton(title: "Connecting", target: nil, action: nil)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 136, height: 44),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = button
        window.orderFront(nil)
        defer { window.close() }
        let mesh = WorkspaceMesh()
        defer { mesh.stop() }
        func inspect() -> NSPopover? {
            let observer = PopoverObserver()
            let center = NotificationCenter.default
            center.addObserver(observer, selector: #selector(PopoverObserver.opening(_:)),
                               name: NSPopover.willShowNotification, object: nil)
            defer { center.removeObserver(observer) }
            mesh.inspect(relativeTo: button)
            return observer.popover
        }
        #expect(inspect() == nil)
        mesh.configure(try fixture.config(enabled: true))
        let initial = try #require(inspect())
        let content = try #require(initial.contentViewController?.view)
        func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }
        let labels = views(content).compactMap { $0 as? NSTextField }
        #expect(labels.map(\.stringValue).contains("Connecting"))
        try Data().write(to: ready)
        try await waitFor { mesh.roster.health == .healthy }
        // Other AppKit suites can dismiss this transient popover while the watcher starts.
        if !initial.isShown { try #require(inspect() === initial) }
        try #require(initial.isShown)
        #expect(labels.map(\.stringValue).contains("Healthy"))
        let pid = try #require(mesh.roster.agents.first.flatMap { Int32($0.id) })
        let restart = try #require(views(content).compactMap { $0 as? NSButton }.first { $0.title == "Restart Watch" })
        restart.performClick(nil)
        #expect(!initial.isShown)
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
        try await waitFor { mesh.roster.health == .healthy }
        let next = try #require(mesh.roster.agents.first.flatMap { Int32($0.id) })
        #expect(next != pid)
        let reopened = try #require(inspect())
        #expect(reopened.isShown)
        mesh.configure(try fixture.config(enabled: false))
        #expect(!reopened.isShown)
        #expect(inspect() == nil)
        #expect(kill(next, 0) == -1 && errno == ESRCH)
    }

    @Test func retiringTheControllerWithoutExplicitStopDoesNotOrphanAWatcher() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        var mesh: WorkspaceMesh? = WorkspaceMesh()
        defer { mesh?.stop() }
        mesh?.configure(try fixture.config(enabled: true))
        try await waitFor { mesh?.roster.health == .healthy }
        let pid = try #require(mesh?.roster.agents.first.flatMap { Int32($0.id) })
        try #require(pid > 1 && getpgid(pid) == pid)
        defer { if getpgid(pid) == pid { kill(pid, SIGKILL) } }
        mesh = nil
        for _ in 0..<50 where kill(pid, 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
    }

    @Test func watcherFailuresKeepTheirSpecificCause() async throws {
        let fixture = try Fixture(script: "exit 23")
        defer { fixture.remove() }
        let config = try fixture.config(enabled: true)
        let mesh = WorkspaceMesh()
        defer { mesh.stop() }
        mesh.configure(config)
        try await waitFor { mesh.roster.health == .disconnected }
        #expect(mesh.roster.issue == .watchExited(23))
        mesh.stop()
        fixture.remove()
        mesh.configure(config)
        #expect(mesh.roster.issue == .launchFailed)
    }

    @Test func menuCombinesLiveAndMappedAgentsAndUsesRawNamesForAssignments() async throws {
        _ = NSApplication.shared
        let fixture = try Fixture()
        defer { fixture.remove() }
        let mesh = WorkspaceMesh()
        defer { mesh.stop() }
        var assignments: [(String, String?)] = []
        func menu(_ id: String) -> NSMenuItem? {
            mesh.assignmentMenu(for: id) { assignments.append(($0, $1)) }
        }
        #expect(menu("desk") == nil)
        let mapping = "\"Live\\nAgent\" = 'mac'\n'Offline # Owner' = 'desk'"
        mesh.configure(try fixture.config(enabled: true, assignments: mapping))
        try await waitFor { mesh.roster.health == .healthy }
        let parent = try #require(autoreleasepool { menu("desk") })
        #expect(parent.title == "Assign Agent to Tile")
        let items = try #require(parent.submenu)
        #expect(items.items.map(\.title) == ["Live Agent", "Offline # Owner"])
        let live = try #require(items.item(withTitle: "Live Agent"))
        let offline = try #require(items.item(withTitle: "Offline # Owner"))
        #expect(live.state == .off && offline.state == .on)
        items.performActionForItem(at: items.index(of: live))
        items.performActionForItem(at: items.index(of: offline))
        #expect(assignments.map(\.0) == ["Live\nAgent", "Offline # Owner"])
        #expect(assignments.map(\.1) == ["desk", nil])

        mesh.configure(try fixture.config(enabled: true))
        let refreshed = try #require(menu("desk")?.submenu)
        #expect(refreshed.items.map(\.title) == ["Live Agent"])
        items.performActionForItem(at: items.index(of: offline))
        #expect(assignments.count == 2)
        mesh.configure(try fixture.config(enabled: false, assignments: mapping))
        #expect(menu("desk") == nil)
        refreshed.performActionForItem(at: 0)
        #expect(assignments.count == 2)
    }

    @Test func onlyOptInStartsTheWatcherAndDisablingCleansUpTheChildAndRoster() async throws {
        _ = NSApplication.shared
        let fixture = try Fixture()
        defer { fixture.remove() }
        let mesh = WorkspaceMesh()
        defer { mesh.stop() }
        var updates: [CotalRoster] = []
        mesh.onChange = { [weak mesh] in if let mesh { updates.append(mesh.roster) } }
        let off = try fixture.config(enabled: false)
        mesh.configure(off)
        try await Task.sleep(for: .milliseconds(80))
        #expect(!FileManager.default.fileExists(atPath: fixture.marker.path))
        #expect(mesh.roster == CotalRoster())
        mesh.configure(try fixture.config(enabled: true))
        try await waitFor { mesh.roster.health == .healthy }
        let pid = try #require(mesh.roster.agents.first.flatMap { Int32($0.id) })
        try #require(pid > 1 && kill(pid, 0) == 0)
        #expect(updates.last == mesh.roster)
        mesh.configure(off)
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
        #expect(mesh.roster == CotalRoster())
        #expect(updates.last == mesh.roster)
    }

    @Test func assignmentsReuseTheWatcherButChangingSpaceOrExecutableRetiresIt() async throws {
        let first = try Fixture()
        defer { first.remove() }
        let second = try Fixture()
        defer { second.remove() }
        let mesh = WorkspaceMesh()
        defer { mesh.stop() }
        mesh.configure(try first.config(enabled: true))
        try await waitFor { mesh.roster.health == .healthy }
        let snapshot = mesh.roster
        let pid = try #require(snapshot.agents.first.flatMap { Int32($0.id) })
        mesh.configure(try first.config(enabled: true, assignments: "'offline' = 'desk'"))
        #expect(mesh.roster == snapshot)
        #expect(kill(pid, 0) == 0)
        mesh.configure(try first.config(enabled: true, space: "test"))
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
        try await waitFor { mesh.roster.health == .healthy }
        let next = try #require(mesh.roster.agents.first.flatMap { Int32($0.id) })
        #expect(next != pid)
        mesh.configure(try second.config(enabled: true, space: "test"))
        #expect(kill(next, 0) == -1 && errno == ESRCH)
        try await waitFor { mesh.roster.health == .healthy }
        let last = try #require(mesh.roster.agents.first.flatMap { Int32($0.id) })
        #expect(last != next)
        mesh.stop()
        #expect(kill(last, 0) == -1 && errno == ESRCH)
    }
}
#endif
