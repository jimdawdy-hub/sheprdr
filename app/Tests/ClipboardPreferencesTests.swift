import AppKit
import Testing
@testable import SheprdrCompanion

@MainActor struct ClipboardPreferencesTests {
    @Test func fourClipboardModesStayReachableAndRequireAnExplicitSave() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.toml")
        let source = WorkspaceSettingsStore.starter.replacingOccurrences(
            of: "max_bytes = 1048576", with: "max_bytes = 8192 # preserve"
        )
        try source.write(to: url, atomically: true, encoding: .utf8)
        let store = try WorkspaceSettingsStore(url: url)
        var saved: [String] = []
        let settings = WorkspaceSettingsController(store: store) { saved.append($0.clipboard.mode) }
        defer { settings.window.close() }
        settings.showKeybindings()
        let window = settings.window
        let page = try #require(window.contentView)
        let tabs = try #require(page.setupViews.compactMap { $0 as? NSSegmentedControl }.first)
        let titles = (0..<tabs.segmentCount).compactMap { tabs.label(forSegment: $0) }
        try #require(titles == ["VM Setup", "Keybindings", "Integrations", "Clipboard"])
        tabs.selectedSegment = 3
        tabs.sendAction(tabs.action, to: tabs.target)
        window.setFrame(NSRect(origin: window.frame.origin, size: window.minSize), display: true)
        let root = try #require(window.contentView)
        root.layoutSubtreeIfNeeded()
        #expect(window.frame.size == window.minSize)
        #expect(window.title == "Clipboard")
        let bar = try #require(root.setupViews.compactMap { $0 as? NSSegmentedControl }.first)
        #expect(bar.selectedSegment == 3)
        #expect(bar.frame.width >= bar.intrinsicContentSize.width - 1)
        #expect(bar.visibleRect.width >= bar.bounds.width - 1)
        let buttons = root.setupViews.compactMap { $0 as? NSButton }
        let modes = ["focused", "shared", "mac_to_guest", "none"]
        let choices = try modes.map { mode in
            try #require(buttons.first { $0.identifier?.rawValue == "clipboard.\(mode)" })
        }
        #expect(choices.map(\.title) == ["Focused", "Shared", "Mac → Guest", "None"])
        #expect(choices.filter { $0.state == .on }.map(\.title) == ["Focused"])
        let save = try #require(buttons.first { $0.identifier?.rawValue == "clipboard.save" })
        #expect(save.title == "Save Clipboard")
        let done = try #require(buttons.first { $0.title == "Done" })
        for button in choices + [save, done] {
            button.scrollToVisible(button.bounds)
            #expect(!button.visibleRect.isEmpty, "\(button.title) is unreachable")
            #expect(button.visibleRect.width >= button.bounds.width - 1, "\(button.title) is clipped")
            #expect(button.frame.width >= button.intrinsicContentSize.width - 1, "\(button.title) is truncated")
        }
        let help = root.setupLabels.joined(separator: " ")
        for phrase in ["RDP", "images", "Sunshine", "SSH", "⌘V", "Ctrl", "Broadcast"] {
            #expect(help.contains(phrase), "Missing clipboard guidance for \(phrase)")
        }
        for (step, index) in [1, 2, 3, 0].enumerated() {
            let previous = try Data(contentsOf: url)
            let choice = choices[index]
            choice.performClick(nil)
            #expect(choices.filter { $0.state == .on }.map(\.title) == [choice.title])
            #expect(saved.count == step)
            #expect(try Data(contentsOf: url) == previous)
            save.performClick(nil)
            let loaded = try WorkspaceSettingsStore(url: url)
            #expect(loaded.config.clipboard.mode == modes[index])
            #expect(loaded.config.clipboard.maxBytes == 8192)
            #expect(try String(contentsOf: url, encoding: .utf8).contains("# preserve"))
        }
        #expect(saved == ["shared", "mac_to_guest", "none", "focused"])
    }

    @Test func reopeningAndFailedSavesShowTheActivePrivacySetting() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try WorkspaceSettingsStore(url: url)
        try store.save(clipboardMode: "shared")
        let settings = WorkspaceSettingsController(store: store) { _ in Issue.record("Applied a failed edit") }
        defer { settings.window.close() }
        func button(_ id: String) throws -> NSButton {
            let root = try #require(settings.window.contentView)
            return try #require(root.setupViews.first { $0.identifier?.rawValue == "clipboard.\(id)" } as? NSButton)
        }
        settings.showClipboard()
        try button("none").performClick(nil)
        settings.showKeybindings()
        settings.showClipboard()
        #expect(try button("shared").state == .on)
        try button("none").performClick(nil)
        try WorkspaceSettingsStore(url: url).save(clipboardMode: "focused")
        try button("save").performClick(nil)
        let root = try #require(settings.window.contentView)
        #expect(root.setupLabels.contains { $0.contains("Clipboard mode changed on disk") })
        #expect(try button("shared").state == .on)
        #expect(try button("none").state == .off)
        #expect(try WorkspaceSettingsStore(url: url).config.clipboard.mode == "focused")
    }
}
