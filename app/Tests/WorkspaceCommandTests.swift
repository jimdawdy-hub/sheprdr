#if canImport(CSheprdrRDP)
import AppKit
import Testing
import UserNotifications
@testable import SheprdrCompanion

extension NativeWorkspaceShellTests {
    private func palette(in menu: NSMenu) throws -> CommandPalette {
        let item = try #require(menu.item(withTitle: "Command Palette…"))
        #expect(item.keyEquivalent == "k" && item.keyEquivalentModifierMask == .command)
        menu.performActionForItem(at: menu.index(of: item))
        return try #require(NSApp.windows.compactMap { $0 as? CommandPalette }.first { $0.isVisible })
    }

    private func runCommand(_ command: String, from menu: NSMenu) throws {
        let panel = try palette(in: menu)
        let editor = try #require(panel.firstResponder as? NSTextView)
        editor.string = command
        editor.didChangeText()
        let enter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        panel.sendEvent(enter)
        #expect(!panel.isVisible)
        panel.close()
    }

    @Test func paletteReleasesHeldKeysAndRestoresOnlyTheSameGuestOnCancel() async throws {
        try await withWorkspace { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView as? WorkspaceContentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let session = try attachReady(cards[0], to: window)
            cards[0].focusButton.performClick(nil)
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "a",
                charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
            #expect(shell.keyboard(event))
            let menu = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            let panel = try palette(in: menu)
            #expect(session.keys == ["0:down", "0:up"])
            #expect(root.focusedGuest?() == nil)
            panel.close()
            #expect(root.focusedGuest?() == session.target)
            let second = try palette(in: menu)
            try attachReady(cards[0], to: window, generation: 2)
            second.close()
            #expect(root.focusedGuest?() == nil)
        }
    }

    @Test func paletteOpensAnUnarmedBroadcastPickerAfterReleasingGuestKeys() async throws {
        try await withWorkspace { window in
            let root = try #require(window.contentView as? WorkspaceContentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            try attachReady(cards[0], to: window)
            try attachReady(cards[1], to: window)
            cards[0].focusButton.performClick(nil)
            try #require(root.focusedGuest?() != nil)
            let menu = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            try runCommand("Broadcast Mode", from: menu)
            let sheet = try #require(window.attachedSheet)
            defer { if window.attachedSheet === sheet { window.endSheet(sheet) } }
            #expect(root.focusedGuest?() == nil)
            #expect(buttons("Start Broadcast", in: sheet).first?.isEnabled == false)
            #expect(buttons(cards[0].tile.label, in: sheet).first?.state == .off)
            #expect(buttons(cards[1].tile.label, in: sheet).first?.state == .off)
        }
    }

    @Test func paletteFindsHostsAndRunsWorkspaceCommands() async throws {
        try await withWorkspace(configure: { file in
            let store = try WorkspaceSettingsStore(url: file)
            for tile in store.config.tiles where tile.kind != .macAnchor {
                var profile = WorkspaceProfile(tile: tile)
                profile.kind = .rdp
                profile.host = "127.0.0.1"
                profile.username = ""
                try store.save(profile: profile)
            }
        }) { window in
            let root = try #require(window.contentView as? WorkspaceContentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let first = try attachReady(cards[0], to: window)
            let second = try attachReady(cards[1], to: window)
            let menu = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            let panel = try palette(in: menu)
            let content = try #require(panel.contentView)
            let scroll = try #require(content.subviews.compactMap { $0 as? NSScrollView }.first)
            let table = try #require(scroll.documentView as? NSTableView)
            let titles = (0..<table.numberOfRows).compactMap {
                table.view(atColumn: 0, row: $0, makeIfNecessary: true)?.subviews.compactMap { $0 as? NSTextField }.first?.stringValue
            }
            panel.close()
            for name in cards.map(\.tile.label) + ["Grid", "Hero + Filmstrip", "2-Up Split", "Zoom", "Open Settings",
                                                   "Reconnect All", "Disconnect All", "Pop Out / Snap Back"] {
                #expect(titles.contains(name))
            }
            #expect(!titles.contains { $0.contains("Cotal") || $0.contains("codex") })
            try runCommand("Kbnt104", from: menu)
            #expect(root.focusedGuest?() == second.target)
            try runCommand("Hero", from: menu)
            #expect(cards[0].isThumbnail && !cards[1].isThumbnail)
            #expect(root.focusedGuest?() == second.target)
            try runCommand("Zoom", from: menu)
            #expect(cards[0].window == nil && cards[1].window === window)
            try runCommand("Split", from: menu)
            #expect(cards[0].window === window && cards[1].window === window && cards[2].window == nil)
            try runCommand("Grid", from: menu)
            #expect(cards.allSatisfy { $0.superview === grid.documentView })
            try runCommand("Pop Out", from: menu)
            let detached = try #require(cards[1].window)
            #expect(detached !== window)
            if detached !== window {
                defer { detached.close() }
                detached.setFrameOrigin(NSPoint(x: 20, y: 40))
                let floating = try palette(in: menu)
                #expect(abs(floating.frame.midX - detached.frame.midX) < 2)
                floating.close()
                try runCommand("Snap Back", from: menu)
                #expect(cards[1].window === window)
            }
            try runCommand("Disconnect All", from: menu)
            #expect(first.disconnected && second.disconnected)
            #expect(root.focusedGuest?() == nil)
            cards[2].removeButton.performClick(nil)
            try #require(cards[2].window == nil)
            try #require(cards.allSatisfy { $0.tile.kind == .rdp && $0.tile.username == nil && $0.tile.host == "127.0.0.1" })
            let active = try attachReady(cards[0], to: window)
            var signIns = 0
            let cancel = Timer(timeInterval: 0.15, repeats: true) { _ in
                MainActor.assumeIsolated {
                    if NSApp.modalWindow != nil { signIns += 1 }
                    NSApp.abortModal()
                }
            }
            RunLoop.main.add(cancel, forMode: .modalPanel)
            defer { cancel.invalidate() }
            let updated = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            try runCommand("Reconnect All", from: updated)
            #expect(active.disconnected && signIns == 2)
            let reconnect = try #require(updated.item(withTitle: "Reconnect All"))
            let disconnect = try #require(updated.item(withTitle: "Disconnect All"))
            let again = try attachReady(cards[1], to: window)
            updated.performActionForItem(at: updated.index(of: reconnect))
            #expect(again.disconnected && signIns == 4)
            let last = try attachReady(cards[0], to: window)
            updated.performActionForItem(at: updated.index(of: disconnect))
            #expect(last.disconnected && signIns == 4)
            try runCommand("Open Settings", from: menu)
            let settings = try #require(NSApp.windows.first { $0.title == "VM Setup" && $0.isVisible })
            settings.close()
        }
    }

    @Test func capturedHostShortcutsMatchViewMenuAndLeaveGuestKeysBalanced() async throws {
        try await withWorkspace { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let content = try #require(window.contentView as? WorkspaceContentView)
            let menu = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            let grid = try #require(content.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let first = try attachReady(cards[0], to: window)
            let second = try attachReady(cards[1], to: window)
            cards[0].focusButton.performClick(nil)
            @MainActor func press(_ key: String, _ code: UInt16, control: Bool = false) throws {
                let both: NSEvent.ModifierFlags = control ? [.control, .command] : .command
                func send(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags, _ keyCode: UInt16) throws {
                    let event = try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: key,
                        charactersIgnoringModifiers: key, isARepeat: false, keyCode: keyCode))
                    _ = shell.keyboard(event)
                }
                try send(.flagsChanged, .command, 0x37)
                if control { try send(.flagsChanged, both, 0x3b) }
                try send(.keyDown, both, code)
                try send(.keyUp, both, code)
                if control { try send(.flagsChanged, .command, 0x3b) }
                try send(.flagsChanged, [], 0x37)
            }
            try press("2", 0x13)
            #expect(content.focusedGuest?() == second.target)
            for (index, key, code) in [(1, "h", UInt16(0x04)), (2, "s", 0x01), (0, "g", 0x05)] {
                let item = try #require(menu.item(withTitle: GuestGridLayout.Mode.allCases[index].rawValue))
                #expect(item.keyEquivalent == key && item.keyEquivalentModifierMask == [.control, .command])
                try press(key, code, control: true)
                let control = window.titlebarAccessoryViewControllers.compactMap { $0.view as? NSSegmentedControl }.first
                #expect(control?.selectedSegment == index)
            }
            try press("k", 0x28)
            let panel = NSApp.windows.compactMap { $0 as? CommandPalette }.first { $0.isVisible }
            #expect(panel != nil)
            #expect(content.focusedGuest?() == nil)
            panel?.close()
            try press("p", 0x23, control: true)
            let popped = try #require(cards[1].window)
            #expect(popped !== window)
            if popped !== window { popped.close() }
            #expect(first.keys.isEmpty && second.keys.isEmpty)
        }
    }

    @Test func numberShortcutPreferencePersistsAndRespectsCustomBindings() async throws {
        try await withWorkspace(configure: { file in
            try WorkspaceSettingsStore(url: file).save(zoomHotkey: "cmd+k", macHotkey: "ctrl+cmd+p")
        }) { _ in
            let menu = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            #expect(menu.item(withTitle: "Command Palette…")?.keyEquivalent == "")
            #expect(menu.item(withTitle: "Pop Out / Snap Back")?.keyEquivalent == "")
            #expect(menu.item(withTitle: "Overview / Zoom")?.keyEquivalent == "k")
            #expect(menu.item(withTitle: "Return to Mac")?.keyEquivalent == "p")
        }
        var url: URL?
        try await withWorkspace(configure: { file in
            url = file
            try WorkspaceSettingsStore(url: file).save(zoomHotkey: "cmd+2", macHotkey: "ctrl+cmd+g", numberShortcuts: false)
        }) { window in
            let file = try #require(url)
            let shell = try #require(window.delegate as? NativeWorkspace)
            let content = try #require(window.contentView as? WorkspaceContentView)
            let grid = try #require(content.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let session = try attachReady(cards[0], to: window)
            cards[0].focusButton.performClick(nil)
            @MainActor func viewMenu() throws -> NSMenu {
                try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            }
            @MainActor func pressThree() throws {
                for (type, code) in [(NSEvent.EventType.flagsChanged, UInt16(0x37)), (.keyDown, 0x14),
                                     (.keyUp, 0x14), (.flagsChanged, 0x37)] {
                    let event = try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: .command,
                        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "3",
                        charactersIgnoringModifiers: "3", isARepeat: false, keyCode: code))
                    _ = shell.keyboard(event)
                }
            }
            try pressThree()
            #expect(session.keys == ["55:down", "20:down", "20:up", "55:up"])
            let menu = try viewMenu()
            #expect(menu.item(withTitle: "Focus Desktop 3")?.keyEquivalent == "")
            #expect(menu.item(withTitle: "Grid")?.keyEquivalent == "")
            let toggle = try #require(menu.item(withTitle: "Use ⌘1–9 to Focus Desktops"))
            #expect(toggle.state == .off)
            menu.performActionForItem(at: menu.index(of: toggle))
            let on = try viewMenu()
            #expect(on.item(withTitle: "Focus Desktop 3")?.keyEquivalent == "3")
            #expect(on.item(withTitle: "Focus Desktop 2")?.keyEquivalent == "")
            #expect(try WorkspaceSettingsStore(url: file).config.window.numberShortcuts)
            try runCommand("Use ⌘1–9", from: on)
            #expect(try !WorkspaceSettingsStore(url: file).config.window.numberShortcuts)
            cards[0].focusButton.performClick(nil)
            session.keys = []
            try pressThree()
            #expect(session.keys.count == 4)
        }
    }

    @Test func onlyEnabledMeshProvidesAgentAssignmentInspectorAndPaletteJumps() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let stub = folder.appendingPathComponent("watch-fixture")
        let log = stub.appendingPathExtension("pids")
        let script = #"""
        #!/bin/sh
        echo $$ >> "$0.pids"
        echo '{"schemaVersion":1,"stream":"watch","type":"snapshot","target":{"space":"main"},"data":{"filter":"roster","connection":{"connected":true},"agents":[{"id":"fixture","name":"Echo Worker","reportedStatus":"Busy"}]}}'
        exec /bin/sleep 20
        """#
        try script.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)
        var url: URL?
        for enabled in [false, true] {
            try await withWorkspace(observer: stub.path, configure: { file in
                url = file
                if enabled { try WorkspaceSettingsStore(url: file).saveCotal(enabled: true, executable: stub.path, space: "main") }
            }) { window in
                let file = try #require(url)
                let root = try #require(window.contentView as? WorkspaceContentView)
                let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
                let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
                let tile = cards[1]
                let title = "Assign Agent to Tile"
                @MainActor func pill() -> String? {
                    tile.subviews.compactMap { $0 as? NSTextField }.map(\.stringValue).first { $0.contains("Echo Worker") }
                }
                if !enabled {
                    #expect(!FileManager.default.fileExists(atPath: log.path))
                    #expect(tile.makeMenu?().item(withTitle: title) == nil && pill() == nil)
                    return
                }
                for _ in 0..<150 where buttons("Healthy", in: window).isEmpty { try await Task.sleep(for: .milliseconds(20)) }
                let badge = try #require(buttons("Healthy", in: window).first)
                final class Inspector: NSObject {
                    var popover: NSPopover?
                    @objc func shown(_ notification: Notification) { popover = notification.object as? NSPopover }
                }
                let presentation = Inspector()
                NotificationCenter.default.addObserver(presentation, selector: #selector(Inspector.shown(_:)),
                    name: NSPopover.willShowNotification, object: nil)
                badge.performClick(nil)
                NotificationCenter.default.removeObserver(presentation)
                let inspector = try #require(presentation.popover?.contentViewController?.view.window)
                let restart = try #require(buttons("Restart Watch", in: inspector).first)
                restart.performClick(nil)
                #expect(presentation.popover?.isShown == false)
                for _ in 0..<150 where buttons("Healthy", in: window).isEmpty { try await Task.sleep(for: .milliseconds(20)) }
                #expect(try String(contentsOf: log, encoding: .utf8).split(separator: "\n").count == 2)
                let assignments = try #require(tile.makeMenu?().item(withTitle: title)?.submenu)
                let echo = try #require(assignments.item(withTitle: "Echo Worker"))
                assignments.performActionForItem(at: assignments.index(of: echo))
                #expect(try WorkspaceSettingsStore(url: file).config.cotal.agentTiles["Echo Worker"] == tile.tile.id)
                #expect(pill() == "Busy · Echo Worker")
                let active = try attachReady(tile, to: window)
                let view = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
                try runCommand("EchWkr", from: view)
                #expect(root.focusedGuest?() == active.target)
                let next = try #require(tile.makeMenu?().item(withTitle: title)?.submenu)
                let checked = try #require(next.item(withTitle: "Echo Worker"))
                #expect(checked.state == .on)
                next.performActionForItem(at: next.index(of: checked))
                #expect(try WorkspaceSettingsStore(url: file).config.cotal.agentTiles["Echo Worker"] == nil)
                #expect(pill() == nil)
                #expect(try String(contentsOf: log, encoding: .utf8).split(separator: "\n").count == 2)
            }
        }
    }

    @Test func sunshineStartupReportsFailuresAndDisconnectAllCancelsPendingWork() async throws {
        try await withWorkspace { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let sidebar = try #require(root.subviews.compactMap { $0 as? WorkspaceSidebar }.first)
            let menu = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.kind == .moonlight })
            shell.startMoonlight(card) { throw SunshineControlError.connectionUnavailable }
            for _ in 0..<100 where card.primary.title == "Cancel" { try await Task.sleep(for: .milliseconds(20)) }
            #expect(!card.doctorButton.isHidden)
            #expect(card.status.toolTip == SunshineControlError.connectionUnavailable.localizedDescription)
            var cancelled = false
            shell.startMoonlight(card) {
                defer { cancelled = Task.isCancelled }
                try await Task.sleep(for: .seconds(10))
                throw SunshineControlError.connectionUnavailable
            }
            try await Task.sleep(for: .milliseconds(40))
            #expect(sidebar.states[card.tile.id] == "Connecting")
            #expect(card.doctorButton.isHidden)
            try runCommand("Disconnect All", from: menu)
            for _ in 0..<50 where !cancelled { try await Task.sleep(for: .milliseconds(10)) }
            #expect(cancelled)
            #expect(card.primary.title == "Connect" && card.status.stringValue == "Disconnected.")
            #expect(sidebar.states[card.tile.id] == nil)
            #expect(card.doctorButton.isHidden)
        }
    }

    @Test func helpExplainsHowToRestorePersistentlyHiddenTiles() async throws {
        try await withWorkspace { _ in
            let help = try #require(NSApp.helpMenu)
            var instructions = ""
            let close = Timer(timeInterval: 0.15, repeats: false) { _ in
                MainActor.assumeIsolated {
                    func text(_ view: NSView) -> String {
                        ((view as? NSTextField)?.stringValue ?? "") + view.subviews.map(text).joined()
                    }
                    if let form = NSApp.modalWindow?.contentView { instructions = text(form) }
                    NSApp.abortModal()
                }
            }
            RunLoop.main.add(close, forMode: .modalPanel)
            defer { close.invalidate() }
            help.performActionForItem(at: help.indexOfItem(withTitle: "Sheprdr Help"))
            #expect(!instructions.contains("for this run"))
            #expect(instructions.contains("Add Back") && instructions.contains("across launches"))
            #expect(instructions.contains("Command Palette") && instructions.contains("Pin for Split"))
        }
    }

    @Test func collapsedDesktopsCanBeRevealedAndNeverLeaveZoomEmpty() async throws {
        try await withWorkspace { window in
            let root = try #require(window.contentView as? WorkspaceContentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let sidebar = try #require(root.subviews.compactMap { $0 as? WorkspaceSidebar }.first)
            let menu = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            let active = try attachReady(cards[1], to: window)
            try attachReady(cards[2], to: window)
            for _ in 0..<100 where sidebar.states.count != 2 { try await Task.sleep(for: .milliseconds(20)) }
            let bar = try #require(buttons("Offline (1)", in: window).first)
            bar.performClick(nil)
            try #require(cards[0].window == nil)
            try runCommand("vm100", from: menu)
            #expect(cards[0].window === window)
            try runCommand("Zoom", from: menu)
            #expect(cards[0].window === window && cards[1].window == nil)
            try runCommand("Grid", from: menu)
            if cards[0].window != nil { bar.performClick(nil) }
            cards[1].zoomButton.performClick(nil)
            #expect(cards[2].window == nil)
            active.status = .disconnected
            for _ in 0..<100 where sidebar.states["vm104"] != nil { try await Task.sleep(for: .milliseconds(20)) }
            #expect(cards[2].window === window)
            #expect(cards[1].window == nil && root.focusedGuest?() == nil)
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Overview / Zoom"))
            #expect(cards[2].window === window)
        }
    }

    @Test func losingPaletteFocusLeavesTheOldDesktopReleased() async throws {
        try await withWorkspace { window in
            let content = try #require(window.contentView as? WorkspaceContentView)
            let grid = try #require(content.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let first = try attachReady(cards[0], to: window)
            cards[0].focusButton.performClick(nil)
            let view = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            let lost = try palette(in: view)
            lost.resignKey()
            #expect(content.focusedGuest?() == nil)
            #expect(!cards[0].selected)
            cards[0].focusButton.performClick(nil)
            let cancel = try palette(in: view)
            cancel.close()
            #expect(content.focusedGuest?() == first.target)
        }
    }

    @Test(arguments: ["disconnect", "replace", "remap", "mac"])
    func agentPaletteIncludesTheMacAndRejectsExpiredJumps(_ change: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stub = directory.appendingPathComponent("observer")
        let script = #"""
        #!/bin/sh
        echo '{"schemaVersion":1,"stream":"watch","type":"snapshot","target":{"space":"main"},"data":{"filter":"roster","connection":{"connected":true},"agents":[{"id":"1","name":"codex"},{"id":"2","name":"mac-codex"}]}}'
        while [ ! -f "$0.expire" ]; do /bin/sleep 0.03; done
        if [ -f "$0.replace" ]; then
            echo '{"schemaVersion":1,"stream":"watch","type":"snapshot","target":{"space":"main"},"data":{"filter":"roster","connection":{"connected":true},"agents":[{"id":"3","name":"codex","reportedStatus":"Idle"}]}}'
        else
            echo '{"schemaVersion":1,"stream":"watch","type":"connection","target":{"space":"main"},"data":{"connected":false}}'
        fi
        exec /bin/sleep 10
        """#
        try script.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)
        try await withWorkspace(observer: stub.path, configure: { file in
            try WorkspaceSettingsStore(url: file).saveCotal(enabled: true, executable: stub.path, space: "main")
        }) { window in
            let root = try #require(window.contentView as? WorkspaceContentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            try attachReady(cards[0], to: window)
            let view = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            for _ in 0..<100 where buttons("Healthy", in: window).isEmpty { try await Task.sleep(for: .milliseconds(20)) }
            let panel = try palette(in: view)
            let content = try #require(panel.contentView)
            let scroll = try #require(content.subviews.compactMap { $0 as? NSScrollView }.first)
            let list = try #require(scroll.documentView as? NSTableView)
            let editor = try #require(panel.firstResponder as? NSTextView)
            editor.string = "mac-codex"
            editor.didChangeText()
            #expect(list.numberOfRows == 1)
            if change == "mac" {
                panel.close()
                try runCommand("mac-codex", from: view)
                for _ in 0..<50 where !window.isMiniaturized { try await Task.sleep(for: .milliseconds(20)) }
                #expect(window.isMiniaturized)
                NSApp.unhide(nil)
                window.deminiaturize(nil)
                return
            }
            editor.string = "codex"
            editor.didChangeText()
            try #require(list.numberOfRows > 0)
            if change == "remap" {
                let menu = try #require(cards[1].makeMenu?().item(withTitle: "Assign Agent to Tile")?.submenu)
                let item = try #require(menu.item(withTitle: "codex"))
                menu.performActionForItem(at: menu.index(of: item))
            } else {
                if change == "replace" { try Data().write(to: stub.appendingPathExtension("replace")) }
                try Data().write(to: stub.appendingPathExtension("expire"))
                let expected = change == "replace" ? "codex · Idle" : "Disconnected"
                for _ in 0..<100 where buttons(expected, in: window).isEmpty { try await Task.sleep(for: .milliseconds(20)) }
                try #require(!buttons(expected, in: window).isEmpty)
            }
            let enter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            panel.sendEvent(enter)
            #expect(!panel.isVisible && root.focusedGuest?() == nil)
        }
    }

    @Test func toolbarActionsUseTheFirstDisplayedDesktopWhenNothingIsSelected() async throws {
        try await withWorkspace { window in
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let sidebar = try #require(root.subviews.compactMap { $0 as? WorkspaceSidebar }.first)
            try attachReady(cards[2], to: window)
            for _ in 0..<100 where sidebar.states.count != 1 { try await Task.sleep(for: .milliseconds(20)) }
            let view = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            view.performActionForItem(at: view.indexOfItem(withTitle: "Overview / Zoom"))
            #expect(cards[2].window === window && cards[0].window == nil)
            view.performActionForItem(at: view.indexOfItem(withTitle: "Overview / Zoom"))
            view.performActionForItem(at: view.indexOfItem(withTitle: "Pop Out / Snap Back"))
            let owner = try #require(cards[2].window)
            #expect(owner !== window && cards[0].window === window)
            if owner !== window { owner.close() }
        }
    }

    @Test func anEmptyGridExplainsWhereTheDesktopsWent() async throws {
        try await withWorkspace { window in
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let label = try #require(root.subviews.compactMap { $0 as? NSTextField }.first)
            let bar = try #require(buttons("Offline (3)", in: window).first)
            bar.performClick(nil)
            #expect(!label.isHidden && label.stringValue.contains("Offline"))
            bar.performClick(nil)
            #expect(label.isHidden)
            for card in cards { card.popOutButton.performClick(nil) }
            defer { for card in cards where card.window !== window { card.window?.close() } }
            #expect(!label.isHidden && label.stringValue.contains("window"))
        }
    }

    @Test func copyScreenshotUsesTheTileOrPaletteSelectionAndLeavesNewerSessionsAlone() async throws {
        try await withWorkspace { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let board = shell.pasteboard
            try #require(board.name != NSPasteboard.Name.general)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let view = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            let one = try attachReady(cards[0], to: window)
            try attachReady(cards[1], to: window)
            let context = try #require(CGContext(data: nil, width: 19, height: 12, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            cards[1].video?.presentRDP(try #require(context.makeImage()), revision: 2)
            cards[0].focusButton.performClick(nil)
            let menu = try #require(cards[1].makeMenu?())
            let copy = try #require(menu.item(withTitle: "Copy Screenshot"))
            menu.performActionForItem(at: menu.index(of: copy))
            for _ in 0..<90 where board.data(forType: .png) == nil { try await Task.sleep(for: .milliseconds(15)) }
            let image = try #require(board.data(forType: .png).flatMap(NSBitmapImageRep.init(data:)))
            #expect(image.pixelsWide == 19 && image.pixelsHigh == 12)
            #expect(cards[1].status.stringValue == "Screenshot copied")
            board.clearContents()
            try runCommand("Copy Screenshot", from: view)
            for _ in 0..<90 where board.data(forType: .png) == nil { try await Task.sleep(for: .milliseconds(15)) }
            let focused = try #require(board.data(forType: .png).flatMap(NSBitmapImageRep.init(data:)))
            #expect(focused.pixelsWide == 8 && focused.pixelsHigh == 8)
            #expect(cards[0].status.stringValue == "Screenshot copied" && !one.disconnected)
            board.clearContents()
            board.setString("newer", forType: .string)
            menu.performActionForItem(at: menu.index(of: copy))
            try attachReady(cards[1], to: window, generation: 12)
            try await Task.sleep(for: .milliseconds(200))
            #expect(board.string(forType: .string) == "newer")
        }
    }

    @Test func screenshotOnlyPublishesTheLatestRequestAndNeverOverwritesANewerCopy() async throws {
        var ranAfterShutdown = false
        try await withWorkspace { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let board = shell.pasteboard
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let active = try attachReady(cards[0], to: window)
            let menu = try #require(cards[0].makeMenu?())
            let copy = try #require(menu.item(withTitle: "Copy Screenshot"))
            @MainActor func take() { menu.performActionForItem(at: menu.index(of: copy)) }
            take()
            board.clearContents()
            board.setString("new item", forType: .string)
            try await Task.sleep(for: .milliseconds(250))
            #expect(board.string(forType: .string) == "new item")
            let empty = DesktopScreenshotTests.RDP()
            empty.target = active.target
            shell.attach(empty, profile: cards[0].tile)
            take()
            try await Task.sleep(for: .milliseconds(200))
            #expect(cards[0].status.stringValue == "Screenshot unavailable")
            let stream = DesktopScreenshotTests.Stream()
            stream.target = .init(id: cards[2].tile.id, generation: 4, transport: .moonlight)
            shell.attach(stream, profile: cards[2].tile)
            let second = try #require(cards[2].makeMenu?())
            let item = try #require(second.item(withTitle: "Copy Screenshot"))
            var cancelled = false
            stream.duringCapture = {
                take()
                cancelled = Task.isCancelled
            }
            second.performActionForItem(at: second.index(of: item))
            try await Task.sleep(for: .milliseconds(200))
            #expect(stream.requests == 1 && cancelled)
            stream.duringCapture = { ranAfterShutdown = true }
            second.performActionForItem(at: second.index(of: item))
        }
        try await Task.sleep(for: .milliseconds(150))
        #expect(!ranAfterShutdown)
    }

    @Test(arguments: [false, true])
    func watchFromMenuAndPaletteFiresOnceAndOpensOnlyTheSameConnection(returnToMac: Bool) async throws {
        var tick: TimeInterval = 1000
        let center = WatchdogCenter()
        try await withWorkspace(prepare: { shell in
            shell.notifications = DesktopNotifications(center: { center })
            shell.uptime = { tick }
        }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView as? WorkspaceContentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let view = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            let one = try attachReady(cards[0], to: window)
            let two = try attachReady(cards[1], to: window)
            var activationRequests = 0
            shell.activateApplication = { activationRequests += 1 }
            one.damageTimestamp = tick
            two.damageTimestamp = tick
            for _ in 0..<40 where one.observations == 0 { try await Task.sleep(for: .milliseconds(15)) }
            let idle = "Notify when idle (30s)"
            let change = "Notify on screen change"
            @MainActor func modes() throws -> NSMenu {
                try #require(cards[0].makeMenu?().item(withTitle: "Watchdog")?.submenu)
            }
            #expect(center.askCount == 0)
            #expect(try modes().item(withTitle: "Off")?.state == .on)
            let menu = try modes()
            try #require(menu.indexOfItem(withTitle: idle) >= 0 && menu.indexOfItem(withTitle: change) >= 0)
            menu.performActionForItem(at: menu.indexOfItem(withTitle: idle))
            #expect(center.askCount == 1)
            center.answer?(true)
            #expect(try modes().item(withTitle: idle)?.state == .on)
            cards[1].focusButton.performClick(nil)
            tick += 29
            try await Task.sleep(for: .milliseconds(200))
            #expect(center.requests.isEmpty)
            tick += 1
            for _ in 0..<60 where center.requests.isEmpty { try await Task.sleep(for: .milliseconds(15)) }
            let alert = try #require(center.requests.first)
            #expect(alert.content.title == cards[0].tile.label && alert.content.body.contains("idle"))
            #expect(try modes().item(withTitle: "Off")?.state == .on)
            tick += 50
            try await Task.sleep(for: .milliseconds(200))
            #expect(center.requests.count == 1 && root.focusedGuest?() == two.target)
            if returnToMac {
                try #require(buttons("Return to Mac", in: window).first).performClick(nil)
            } else {
                window.miniaturize(nil)
            }
            for _ in 0..<80 where !window.isMiniaturized { try await Task.sleep(for: .milliseconds(20)) }
            try #require(window.isMiniaturized)
            if returnToMac {
                #expect(root.focusedGuest?() == nil)
            }
            #expect(activationRequests == 0)
            shell.notifications.open(alert, action: UNNotificationDefaultActionIdentifier)
            for _ in 0..<80 where window.isMiniaturized || !window.isVisible { try await Task.sleep(for: .milliseconds(20)) }
            #expect(!window.isMiniaturized)
            #expect(window.isVisible && window.firstResponder === root)
            #expect(activationRequests == 1)
            #expect(root.focusedGuest?() == one.target)
            try runCommand(change, from: view)
            #expect(try modes().item(withTitle: change)?.state == .on)
            tick += 1
            one.damageTimestamp = tick
            for _ in 0..<60 where center.requests.count < 2 { try await Task.sleep(for: .milliseconds(15)) }
            #expect(center.requests.count == 2 && center.requests.last?.content.body.contains("changed") == true)
            try runCommand(idle, from: view)
            #expect(try modes().item(withTitle: idle)?.state == .on)
            try runCommand("Toggle Watchdog", from: view)
            #expect(try modes().item(withTitle: "Off")?.state == .on)
            try runCommand("Toggle Watchdog", from: view)
            #expect(try modes().item(withTitle: idle)?.state == .on)
            cards[1].focusButton.performClick(nil)
            try attachReady(cards[0], to: window, generation: 9)
            shell.notifications.open(alert, action: UNNotificationDefaultActionIdentifier)
            #expect(activationRequests == 1)
            #expect(root.focusedGuest?() == two.target)
            #expect(try modes().item(withTitle: "Off")?.state == .on)
        }
    }

    @Test func watchStartsAtTheClickBeforeTheFirstPoll() async throws {
        var tick: TimeInterval = 1000
        let center = WatchdogCenter()
        try await withWorkspace(prepare: { shell in
            shell.notifications = DesktopNotifications(center: { center })
            shell.uptime = { tick }
        }) { window in
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let card = try #require(cards.first)
            let session = try attachReady(card, to: window)
            session.damageTimestamp = tick
            let menu = try #require(card.makeMenu?().item(withTitle: "Watchdog")?.submenu)
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Notify on screen change"))
            center.answer?(true)
            #expect(session.observations == 1)
            tick += 0.5
            session.damageTimestamp = tick
            for _ in 0..<80 where center.requests.isEmpty { try await Task.sleep(for: .milliseconds(15)) }
            #expect(center.requests.count == 1 && center.requests.first?.content.body.contains("changed") == true)
        }
    }
}
#endif
