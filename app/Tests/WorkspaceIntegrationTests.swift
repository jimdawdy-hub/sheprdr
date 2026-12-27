import AppKit
import Testing
@testable import SheprdrCompanion

struct WorkspaceIntegrationTests {
    private let minimal = """
    [window]
    zoom_hotkey = "ctrl+opt+shift+z"
    mac_hotkey = "ctrl+opt+shift+m"
    [clipboard]
    mode = "focused"
    max_bytes = 1048576
    [[tiles]]
    id = "mac"
    label = "Mac"
    kind = "mac_anchor"

    """

    @Test func worksWithoutCotalInstalledOrConfigured() throws {
        let workspace = try WorkspaceConfig.load(Data(minimal.utf8))
        #expect(workspace.cotal.space == "main")
        #expect(workspace.cotal.executable.lastPathComponent == "cotal")
        #expect(workspace.cotal.agentTiles.isEmpty)
    }

    @Test func onlyExplicitTrueEnablesCotal() throws {
        let legacy = minimal + """
        [cotal]
        executable = "/usr/bin/false"
        space = "team"
        [cotal.agent_tiles]
        "desk" = "mac"
        """
        for text in [minimal, legacy, WorkspaceSettingsStore.starter, minimal + "[cotal]\nenabled = false"] {
            let config = try WorkspaceConfig.load(Data(text.utf8))
            #expect(!config.cotal.enabled)
        }
        let old = try WorkspaceConfig.load(Data(legacy.utf8))
        #expect(old.cotal.agentTiles == ["desk": "mac"])
        #expect(old.cotal.space == "team")
        let enabled = try WorkspaceConfig.load(Data((minimal + "[cotal]\nenabled = true").utf8))
        #expect(enabled.cotal.enabled)
        #expect(throws: (any Error).self) {
            try WorkspaceConfig.load(Data((minimal + "[cotal]\nenabled = 'yes'").utf8))
        }
    }

    @Test func unsafeWatcherPathsLeaveTheFileIntact() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(minimal.utf8).write(to: url)
        let store = try WorkspaceSettingsStore(url: url)
        #expect(throws: (any Error).self) {
            try store.saveCotal(enabled: true, executable: "/usr/bin/false\0suffix", space: "main")
        }
        #expect(try Data(contentsOf: url) == Data(minimal.utf8))
    }

    @Test func enablingLegacyIntegrationKeepsAssignmentsAndRejectsAStaleExecutable() throws {
        let source = minimal + """
        [cotal]
        executable = '/usr/bin/false'  # trusted program
        space = "main"
        [cotal.agent_tiles]
        'desk' = 'mac'
        """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(source.utf8).write(to: url)
        let store = try WorkspaceSettingsStore(url: url)
        let stale = try WorkspaceSettingsStore(url: url)
        let config = try store.saveCotal(enabled: true, executable: "/usr/bin/true", space: "main")
        #expect(config.cotal.enabled)
        #expect(config.cotal.agentTiles == ["desk": "mac"])
        let saved = try String(contentsOf: url, encoding: .utf8)
        #expect(saved.contains("  # trusted program"))
        #expect(saved.hasSuffix("'desk' = 'mac'"))
        #expect(throws: WorkspaceEditError.self) {
            try stale.saveCotal(enabled: true, executable: "/usr/bin/false", space: "other")
        }
        #expect(try String(contentsOf: url, encoding: .utf8) == saved)
    }

    @Test func agentNamesRoundTripAsSingleKeysThroughReassignmentAndRemoval() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let source = minimal + "[cotal]\nenabled = true\nexecutable = '/usr/bin/false'\n"
        try Data(source.utf8).write(to: url)
        let store = try WorkspaceSettingsStore(url: url)
        let desktop = WorkspaceProfile(host: "desktop.example")
        try store.save(profile: desktop)
        let agent = "build.gpu = \"A\" #1"
        try store.assign(agent: agent, to: "mac")
        let other = try WorkspaceSettingsStore(url: url)
        #expect(other.config.cotal.agentTiles == [agent: "mac"])
        try other.assign(agent: "second", to: "mac")
        try store.assign(agent: agent, to: desktop.id)
        #expect(store.config.cotal.agentTiles == [agent: desktop.id, "second": "mac"])
        #expect(throws: WorkspaceEditError.self) { try other.assign(agent: agent, to: nil) }
        #expect(throws: (any Error).self) { try store.assign(agent: agent, to: "missing") }
        #expect(try WorkspaceSettingsStore(url: url).config.cotal.agentTiles[agent] == desktop.id)
        try store.assign(agent: agent, to: nil)
        #expect(try WorkspaceSettingsStore(url: url).config.cotal.agentTiles == ["second": "mac"])
        #expect(try String(contentsOf: url, encoding: .utf8).hasPrefix(source))
    }

    @Test func removingAnAssignmentPreservesItsCommentAndOtherCotalOptions() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let text = (minimal + """
        [cotal]
        enabled = true
        extra = "keep"
        [cotal.agent_tiles]
        'a # = b' = 'mac' # user note
        other = "mac"
        """).replacingOccurrences(of: "\n", with: "\r\n")
        try Data(text.utf8).write(to: url)
        let store = try WorkspaceSettingsStore(url: url)
        try store.assign(agent: "a # = b", to: nil)
        let saved = try String(contentsOf: url, encoding: .utf8)
        #expect(saved == text.replacingOccurrences(of: "'a # = b' = 'mac'", with: ""))
    }

    @MainActor @Test func keybindingsCanLeaveCommandDigitsToTheGuest() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(minimal.utf8).write(to: url)
        let store = try WorkspaceSettingsStore(url: url)
        let settings = WorkspaceSettingsController(store: store) { _ in }
        settings.showKeybindings()
        defer { settings.window.close() }
        let panel = try #require(settings.window.contentView)
        let digits = try #require(panel.control(NSButton.self, "keys.numberShortcuts"))
        let save = try #require(panel.control(NSButton.self, "keys.save"))
        #expect(digits.state == .on)
        digits.performClick(nil)
        save.performClick(nil)
        let saved = try String(contentsOf: url, encoding: .utf8)
        #expect(saved.contains("number_shortcuts = false"))
        settings.showKeybindings()
        let reopened = try #require(settings.window.contentView)
        #expect(reopened.control(NSButton.self, "keys.numberShortcuts")?.state == .off)
    }

    @MainActor @Test func integrationsTabAddsAndDisablesTheWatcherInAnExistingWorkspace() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(minimal.utf8).write(to: url)
        let store = try WorkspaceSettingsStore(url: url)
        var changes: [Bool] = []
        let settings = WorkspaceSettingsController(store: store) { changes.append($0.cotal.enabled) }
        settings.showKeybindings()
        defer { settings.window.close() }
        let tabs = try #require(settings.window.contentView?.control(NSSegmentedControl.self))
        let tab = try #require((0..<tabs.segmentCount).first { tabs.label(forSegment: $0) == "Integrations" })
        tabs.selectedSegment = tab
        tabs.sendAction(tabs.action, to: tabs.target)
        let panel = try #require(settings.window.contentView)
        let enabled = try #require(panel.control(NSButton.self, "cotal.enabled"))
        let path = try #require(panel.control(NSTextField.self, "cotal.executable"))
        let space = try #require(panel.control(NSTextField.self, "cotal.space"))
        let save = try #require(panel.control(NSButton.self, "cotal.save"))
        #expect(enabled.state == .off)
        path.stringValue = "/usr/bin/false"
        space.stringValue = "team"
        enabled.performClick(nil)
        save.performClick(nil)
        let saved = try WorkspaceSettingsStore(url: url).config.cotal
        #expect(saved.enabled)
        #expect(saved.executable.path == "/usr/bin/false")
        #expect(saved.space == "team")
        enabled.performClick(nil)
        save.performClick(nil)
        #expect(changes == [true, false])
        #expect(try !WorkspaceSettingsStore(url: url).config.cotal.enabled)
        #expect(try String(contentsOf: url, encoding: .utf8).hasPrefix(minimal))
    }
}

private extension NSView {
    func control<T: NSView>(_ type: T.Type, _ id: String? = nil) -> T? {
        if let control = self as? T, id == nil || identifier?.rawValue == id { return control }
        return subviews.compactMap { $0.control(type, id) }.first
    }
}
