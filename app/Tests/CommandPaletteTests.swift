import AppKit
import Testing
@testable import SheprdrCompanion

@Test func commandPaletteRanksExactTitlesBeforePrefixesDetailsAndAbbreviations() {
    let entries = [
        PaletteCommand(title: "Zulu Orange Ocean Mango", detail: "", action: {}),
        PaletteCommand(title: "Studio", detail: "zoom", action: {}),
        PaletteCommand(title: "Toggle Zoom", detail: "", action: {}),
        PaletteCommand(title: "Zoom Desktop", detail: "", action: {}),
        PaletteCommand(title: "Zoom", detail: "", action: {}),
        PaletteCommand(title: "Reconnect All", detail: "", action: {})
    ]
    #expect(PaletteCommand.matching(entries, query: "  ZOoM ").map(\.title) == [
        "Zoom", "Zoom Desktop", "Toggle Zoom", "Studio", "Zulu Orange Ocean Mango"
    ])
    #expect(PaletteCommand.matching(entries, query: "\n ").map(\.title) == entries.map(\.title))
    #expect(PaletteCommand.matching(entries, query: "rcall").map(\.title) == ["Reconnect All"])
    #expect(PaletteCommand.matching(entries, query: "zzz").isEmpty)
}

@Test func commandPaletteMatchesAcrossHostNamesAndDetailsWithStableTieBreaking() {
    let entries = [
        PaletteCommand(title: "Édition", detail: "Sunshine · studio.local", action: {}),
        PaletteCommand(title: "Édition", detail: "RDP · archive.local", action: {}),
        PaletteCommand(title: "Édition", detail: "RDP · studio.local", action: {})
    ]
    #expect(PaletteCommand.matching(entries, query: "  edition   RdP ").map(\.detail)
        == ["RDP · archive.local", "RDP · studio.local"])
    #expect(PaletteCommand.matching(entries, query: "stdloc rdp").map(\.detail) == ["RDP · studio.local"])
    #expect(PaletteCommand.matching(entries, query: "eDITiON").count == 3)
}

@Suite(.enabled(if: CGSessionCopyCurrentDictionary() != nil, "Requires a graphical login."))
@MainActor struct CommandPaletteTests {
    private func parent() -> NSWindow {
        _ = NSApplication.shared
        return NSWindow(contentRect: NSRect(x: 100, y: 100, width: 800, height: 520),
                        styleMask: [.titled], backing: .buffered, defer: false)
    }

    private func key(_ code: UInt16, _ characters: String, in panel: NSPanel) throws {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        panel.sendEvent(event)
    }

    private func results(_ palette: NSPanel) throws -> NSTableView {
        let panel = try #require(palette.contentView)
        let scroll = try #require(panel.subviews.compactMap { $0 as? NSScrollView }.first)
        return try #require(scroll.documentView as? NSTableView)
    }

    @Test func commandPaletteNavigatesAndDismissesBeforeRunningTheSelection() throws {
        let window = parent()
        let palette = CommandPalette()
        defer { palette.close() }
        var events: [String] = []
        let commands = ["Grid", "Hero", "Split"].map { title in
            PaletteCommand(title: title, detail: "View") {
                #expect(!palette.isVisible)
                events.append(title)
            }
        }
        palette.show(commands: commands, relativeTo: window) { chosen in events.append("Closed \(chosen)") }
        let table = try results(palette)
        #expect(palette.isVisible)
        #expect(palette.isFloatingPanel)
        #expect(palette.firstResponder is NSTextView)
        #expect(table.selectedRow == 0)
        try key(125, "\u{f701}", in: palette)
        try key(125, "\u{f701}", in: palette)
        #expect(table.selectedRow == 2)
        try key(126, "\u{f700}", in: palette)
        #expect(table.selectedRow == 1)
        #expect(events.isEmpty)
        try key(36, "\r", in: palette)
        palette.close()
        #expect(events == ["Closed true", "Hero"])
    }

    @Test func commandPaletteFiltersLiveAndDoesNothingOnAnEmptyReturn() throws {
        let window = parent()
        let palette = CommandPalette()
        defer { palette.close() }
        var actions: [String] = []
        let commands = [
            PaletteCommand(title: "Studio", detail: "Sunshine") { actions.append("studio") },
            PaletteCommand(title: "Copy Screenshot", detail: "Clipboard") { actions.append("screenshot") }
        ]
        palette.show(commands: commands, relativeTo: window) { selected in #expect(selected) }
        let table = try results(palette)
        let editor = try #require(palette.firstResponder as? NSTextView)
        editor.string = "zzzzz"
        editor.didChangeText()
        #expect(table.numberOfRows == 0)
        try key(36, "\r", in: palette)
        #expect(palette.isVisible)
        #expect(actions.isEmpty)
        editor.string = "cpysc"
        editor.didChangeText()
        #expect(table.numberOfRows == 1)
        #expect(table.selectedRow == 0)
        try key(36, "\r", in: palette)
        #expect(actions == ["screenshot"])
        #expect(!palette.isVisible)
    }

    @Test func commandPaletteExposesSearchAndResultsToAccessibility() throws {
        let window = parent()
        let palette = CommandPalette()
        defer { palette.close() }
        let command = PaletteCommand(title: "Studio", detail: "Sunshine · studio.local", action: {})
        let long = PaletteCommand(title: String(repeating: "Lab ", count: 50),
                                  detail: String(repeating: "RDP ", count: 50), action: {})
        palette.show(commands: [command, long], relativeTo: window) { _ in }
        let content = try #require(palette.contentView)
        content.layoutSubtreeIfNeeded()
        let search = try #require(content.subviews.compactMap { $0 as? NSSearchField }.first)
        let table = try results(palette)
        #expect(search.accessibilityLabel() == "Search commands")
        #expect(table.accessibilityLabel() == "Matching commands")
        let row = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
        row.layoutSubtreeIfNeeded()
        #expect(row.isAccessibilityElement())
        #expect(row.bounds.width > 400)
        #expect(table.visibleRect.width >= 500)
        #expect(row.bounds.width <= table.visibleRect.width)
        #expect(row.accessibilityLabel() == "Studio Sunshine · studio.local")
        let labels = row.subviews.compactMap { $0 as? NSTextField }
        try #require(labels.map(\.stringValue) == [command.title, command.detail])
        #expect(labels[0].frame.maxX < labels[1].frame.minX)
        for label in labels {
            #expect(label.frame.width > 20)
            #expect(row.bounds.contains(label.frame))
        }
        let extra = try #require(table.view(atColumn: 0, row: 1, makeIfNecessary: true))
        extra.layoutSubtreeIfNeeded()
        let pieces = extra.subviews.compactMap { $0 as? NSTextField }
        try #require(pieces.count == 2)
        for piece in pieces {
            #expect(piece.frame.width > 80)
            #expect(extra.bounds.contains(piece.frame))
        }
        #expect(pieces[0].frame.maxX < pieces[1].frame.minX)
    }

    @Test func commandPaletteCancelsOncePerPresentationAndResetsTheSearch() throws {
        let window = parent()
        let palette = CommandPalette()
        defer { palette.close() }
        var dismissals: [Bool] = []
        let commands = [PaletteCommand(title: "Disconnect All", detail: "") { Issue.record("Unselected command ran") }]
        palette.show(commands: commands, relativeTo: window) { dismissals.append($0) }
        let editor = try #require(palette.firstResponder as? NSTextView)
        editor.string = "disconnect"
        editor.didChangeText()
        try key(53, "\u{1b}", in: palette)
        palette.close()
        #expect(!palette.isVisible)
        #expect(dismissals == [false])
        palette.show(commands: commands, relativeTo: window) { dismissals.append($0) }
        #expect((palette.firstResponder as? NSTextView)?.string == "")
        palette.resignKey()
        palette.close()
        #expect(!palette.isVisible)
        #expect(dismissals == [false, false])
    }
}
