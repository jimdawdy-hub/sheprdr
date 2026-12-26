#if canImport(CSheprdrRDP)
import AppKit
import Testing
@testable import SheprdrCompanion

extension NativeWorkspaceShellTests {
    private static let broadcastWarning = "BROADCASTING INPUT TO 2 DESKTOPS — PRESS ESC OR CLICK TO STOP"

    private func broadcastCards(_ window: NSWindow) throws -> [NativeTileCard] {
        let content = try #require(window.contentView)
        let grid = try #require(content.subviews.compactMap { $0 as? NativeGuestGrid }.first)
        let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
        try #require(cards.count == 3)
        return cards
    }

    private func chooseBroadcast(_ targets: [NativeTileCard], in window: NSWindow) async throws {
        let menu = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
        let item = try #require(menu.item(withTitle: "Broadcast Mode…"))
        menu.performActionForItem(at: menu.index(of: item))
        let sheet = try #require(window.attachedSheet)
        defer { if window.attachedSheet === sheet { window.endSheet(sheet) } }
        let start = try #require(buttons("Start Broadcast", in: sheet).first)
        #expect(!start.isEnabled)
        for (index, card) in targets.enumerated() {
            let box = try #require(buttons(card.tile.label, in: sheet).first)
            try #require(box.state == .off)
            box.performClick(nil)
            #expect(start.isEnabled == (index > 0))
        }
        start.performClick(nil)
        for _ in 0..<100 where window.attachedSheet != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(window.attachedSheet == nil)
    }

    @discardableResult private func pressKey(_ code: UInt16, _ text: String, in window: NSWindow,
        type: NSEvent.EventType = .keyDown, flags: NSEvent.ModifierFlags = []) throws -> Bool {
        let shell = try #require(window.delegate as? NativeWorkspace)
        let key = try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: text,
            charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
        return shell.keyboard(key)
    }

    @Test func broadcastKeysOnlyReachCheckedSessionsAndEscapeReleasesThem() async throws {
        try await withWorkspace { window in
            let cards = try broadcastCards(window)
            let peers = try cards.map { try attachReady($0, to: window) }
            cards[1].focusButton.performClick(nil)
            try await chooseBroadcast([cards[0], cards[2]], in: window)
            let banner = try #require(buttons(Self.broadcastWarning, in: window).first)
            #expect(!banner.isHidden && banner.frame.width == window.contentView?.bounds.width)
            let background = try #require(banner.layer?.backgroundColor.flatMap { NSColor(cgColor: $0) }?.usingColorSpace(.sRGB))
            #expect(background.redComponent > 0.65 && background.greenComponent < 0.2 && background.blueComponent < 0.25)
            #expect(!banner.isBordered && banner.contentTintColor == .white && (banner.font?.pointSize ?? 0) >= 13)
            #expect(try pressKey(0, "a", in: window, flags: [.shift]))
            #expect(peers[0].keys == ["56:down", "0:down"])
            #expect(peers[2].keys == peers[0].keys)
            #expect(try pressKey(53, "\u{1B}", in: window))
            #expect(peers[0].keys == ["56:down", "0:down", "0:up", "56:up"])
            #expect(peers[2].keys == peers[0].keys)
            #expect(peers[1].keys.isEmpty)
            #expect(banner.isHidden)
            #expect(try !pressKey(1, "s", in: window))
            try await chooseBroadcast([cards[0], cards[2]], in: window)
            #expect(!banner.isHidden)
            banner.performClick(nil)
            #expect(banner.isHidden)
            #expect(try !pressKey(1, "s", in: window))
        }
    }

    @Test(arguments: ["none", "mac_to_guest"])
    func releasedClipboardPolicyControlsEveryTileAndLeavesGuestShortcutsUsable(_ mode: String) async throws {
        try await withWorkspace(configure: { file in
            try WorkspaceSettingsStore(url: file).save(clipboardMode: mode)
        }) { window in
            let cards = try broadcastCards(window)
            let root = try #require(window.contentView as? WorkspaceContentView)
            for card in cards {
                let session = try attachReady(card, to: window)
                card.focusButton.performClick(nil)
                card.layoutSubtreeIfNeeded()
                #expect(card.sendClipboard.isHidden == (mode == "none"))
                #expect(card.oneWayClipboard == (mode == "mac_to_guest"))
                #expect((root.focusedGuest?() == nil) == (mode == "none"))
                if mode == "none" {
                    #expect(!card.sendClipboard.isEnabled)
                    #expect(try pressKey(9, "v", in: window, flags: .command))
                    try pressKey(9, "v", in: window, type: .keyUp, flags: .command)
                    try pressKey(55, "", in: window, type: .flagsChanged)
                    #expect(session.keys == ["55:down", "9:down", "9:up", "55:up"])
                }
            }
        }
    }

    @Test(arguments: ["window", "app", "sleep", "minimize", "disconnect", "replace", "zoom", "focus", "hidden", "scrolled", "failed"])
    func broadcastStopsAndReleasesEveryMarkedTileWhenItsScopeEnds(_ reason: String) async throws {
        try await withWorkspace { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let cards = try broadcastCards(window)
            let peers = try cards.map { try attachReady($0, to: window) }
            try await chooseBroadcast([cards[0], cards[2]], in: window)
            let banner = try #require(buttons(Self.broadcastWarning, in: window).first)
            #expect(cards.map(\.broadcasting) == [true, false, true])
            #expect(cards[0].layer?.borderWidth == 3 && cards[2].layer?.borderWidth == 3)
            #expect(try pressKey(0, "a", in: window))
            var replacement: ReadySession?
            switch reason {
            case "window": shell.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
            case "app": shell.applicationDidResignActive(Notification(name: NSApplication.didResignActiveNotification))
            case "sleep": shell.workspaceEvents.post(name: NSWorkspace.willSleepNotification, object: nil)
            case "minimize":
                (shell as NSWindowDelegate).windowWillMiniaturize?(Notification(name: NSWindow.willMiniaturizeNotification, object: window))
            case "disconnect": cards[2].primary.performClick(nil)
            case "replace": replacement = try attachReady(cards[2], to: window, generation: 2)
            case "zoom": cards[0].zoomButton.performClick(nil)
            case "focus": cards[1].focusButton.performClick(nil)
            case "hidden":
                cards[2].isHidden = true
                shell.frames?.fire()
            case "scrolled":
                let clip = try #require(cards[2].enclosingScrollView?.contentView)
                cards[2].setFrameOrigin(NSPoint(x: 0, y: clip.bounds.maxY + 10))
                NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: clip)
            default:
                peers[2].status = .failed("Lost connection")
                _ = try pressKey(1, "s", in: window)
            }
            #expect(banner.isHidden)
            #expect(cards.map(\.broadcasting) == [false, false, false])
            #expect(peers[0].keys == ["0:down", "0:up"])
            #expect(peers[2].keys == peers[0].keys)
            #expect(peers[1].keys.isEmpty)
            #expect(replacement?.keys.isEmpty ?? true)
        }
    }

    @Test func broadcastPickerExcludesHiddenTilesAndRejectsAReconnectedRecipient() async throws {
        try await withWorkspace { window in
            let cards = try broadcastCards(window)
            let peers = try cards.map { try attachReady($0, to: window) }
            cards[1].isHidden = true
            let menu = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            let item = try #require(menu.item(withTitle: "Broadcast Mode…"))
            menu.performActionForItem(at: menu.index(of: item))
            let sheet = try #require(window.attachedSheet)
            defer { if window.attachedSheet === sheet { window.endSheet(sheet) } }
            #expect(buttons(cards[1].tile.label, in: sheet).isEmpty)
            for card in [cards[0], cards[2]] {
                try #require(buttons(card.tile.label, in: sheet).first).performClick(nil)
            }
            let replacement = try attachReady(cards[2], to: window, generation: 2)
            try #require(buttons("Start Broadcast", in: sheet).first).performClick(nil)
            for _ in 0..<100 where window.attachedSheet != nil { try await Task.sleep(for: .milliseconds(20)) }
            try #require(window.attachedSheet == nil)
            #expect(buttons(Self.broadcastWarning, in: window).first?.isHidden != false)
            #expect(try !pressKey(1, "s", in: window))
            #expect(peers.flatMap(\.keys).isEmpty && replacement.keys.isEmpty)
        }
    }

    @Test(arguments: ["shared", "mac_to_guest", "focused"])
    func broadcastPasteTemporarilyOverridesWiderSharingAndNeverReplaysToAnUncheckedSession(_ mode: String) async throws {
        try await withWorkspace(configure: { file in
            try WorkspaceSettingsStore(url: file).save(clipboardMode: mode)
        }) { window in
            let root = try #require(window.contentView as? WorkspaceContentView)
            let shell = try #require(window.delegate as? NativeWorkspace)
            let board = shell.pasteboard
            var now = 1_000_000_000.0
            shell.uptime = { now }
            let cards = try broadcastCards(window)
            let peers = try cards.map { card in
                try attachReady(card, to: window)
                let peer = RDPClipboardTests.Peer(card.tile.id, 2)
                shell.attach(peer, profile: card.tile)
                return peer
            }
            shell.frames?.fire()
            cards[1].focusButton.performClick(nil)
            try await chooseBroadcast([cards[0], cards[2]], in: window)
            #expect(cards.allSatisfy { $0.sendClipboard.isHidden && !$0.sendClipboard.isEnabled })
            #expect(peers.allSatisfy { !$0.active })
            for (index, method) in ["menu", "paste", "terminal"].enumerated() {
                board.clearContents()
                board.setString(method, forType: .string)
                now += 1
                shell.frames?.fire()
                if method == "menu" {
                    root.paste(nil)
                } else {
                    let modifiers: NSEvent.ModifierFlags = method == "terminal" ? [.command, .shift] : [.command]
                    #expect(try pressKey(9, "v", in: window, flags: modifiers))
                    try pressKey(9, "v", in: window, type: .keyUp, flags: modifiers)
                }
                board.clearContents()
                board.setString("after keydown", forType: .string)
                for _ in 0..<50 where peers[0].pasted.count <= index || peers[2].pasted.count <= index {
                    try await Task.sleep(for: .milliseconds(10))
                }
                await Task.yield()
            }
            for peer in [peers[0], peers[2]] {
                let values = peer.pasted.compactMap { if case let .text(text) = $0 { return text.text }; return nil }
                #expect(values == ["menu", "paste", "terminal"])
                #expect(peer.terminal == [false, false, true])
            }
            #expect(peers[1].pasted.isEmpty)
            #expect(try pressKey(53, "\u{1b}", in: window))
            now += 1
            shell.frames?.fire()
            #expect(peers.allSatisfy { $0.offered.isEmpty })
            #expect(cards.allSatisfy { !$0.sendClipboard.isHidden })
            if mode != "focused" {
                board.clearContents()
                board.setString("after broadcast", forType: .string)
                now += 1
                shell.frames?.fire()
                #expect(peers.allSatisfy { $0.texts == ["after broadcast"] })
            }
        }
    }

    @Test(arguments: ["disconnected", "disconnected during paste", "hidden during paste"])
    func broadcastEditPasteRejectsAStaleRecipientBeforeTheNextFrameTick(_ reason: String) async throws {
        try await withWorkspace { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView as? WorkspaceContentView)
            let cards = try broadcastCards(window)
            let peers = try cards.prefix(2).map { card in
                try attachReady(card, to: window)
                let peer = RDPClipboardTests.Peer(card.tile.id)
                shell.attach(peer, profile: card.tile)
                return peer
            }
            try await chooseBroadcast(Array(cards.prefix(2)), in: window)
            let banner = try #require(buttons(Self.broadcastWarning, in: window).first)
            shell.frames?.invalidate()
            shell.pasteboard.clearContents()
            shell.pasteboard.setString("must stay local", forType: .string)
            if reason == "disconnected" { peers[1].status = .disconnected }
            root.paste(nil)
            if reason == "disconnected" { #expect(banner.isHidden && root.focusedGuest?() == nil) }
            if reason == "disconnected during paste" { peers[1].status = .disconnected }
            if reason == "hidden during paste" { cards[1].isHidden = true }
            for _ in 0..<60 where !banner.isHidden && peers[0].pasted.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            try await Task.sleep(for: .milliseconds(100))
            #expect(banner.isHidden && root.focusedGuest?() == nil)
            #expect(peers.allSatisfy { $0.pasted.isEmpty })
        }
    }

    @Test func broadcastCapsLockUsesEachSelectedProtocolAndKeepsPointerInputLocal() async throws {
        try await withWorkspace { window in
            let cards = try broadcastCards(window)
            let first = try attachReady(cards[0], to: window)
            let second = try attachReady(cards[1], to: window)
            let stream = try attachReady(cards[2], to: window, transport: .moonlight)
            try await chooseBroadcast(cards, in: window)
            #expect(first.synchronizedCaps.count == 1)
            #expect(second.synchronizedCaps == first.synchronizedCaps)
            #expect(try pressKey(57, "", in: window, type: .flagsChanged, flags: .capsLock))
            #expect(try pressKey(57, "", in: window, type: .flagsChanged))
            #expect(first.synchronizedCaps.suffix(2) == [true, false])
            #expect(second.synchronizedCaps == first.synchronizedCaps)
            #expect(stream.keys == ["57:down", "57:up", "57:down", "57:up"])
            let click = GuestPointerEvent.button(.left, down: true, at: .init(x: 1, y: 2))
            cards[0].video?.onPointer?(click)
            #expect(first.pointers == [click])
            #expect(second.pointers.isEmpty && stream.pointers.isEmpty)
        }
    }

    @Test(arguments: ["Address", "RDP port", "User name", "Sunshine address", "Sunshine app"])
    func broadcastExcludesAnEditedProfileUntilItsLiveSessionMatches(_ field: String) async throws {
        try await withWorkspace { window in
            let cards = try broadcastCards(window)
            let peers = try cards.map { try attachReady($0, to: window) }
            let index = field.hasPrefix("Sunshine") ? 2 : 0
            let changed = cards[index]
            let old = changed.tile
            let actions = try #require(changed.makeMenu?())
            actions.performActionForItem(at: actions.indexOfItem(withTitle: "Edit Profile"))
            let editor = try #require(NSApp.windows.first { $0.isVisible && $0.title == "VM Setup" })
            defer { editor.close() }
            let form = try #require(editor.contentView)
            let label = field == "Sunshine address" ? "Address" : field
            let input = try #require(form.setupControl(label, as: NSTextField.self))
            input.stringValue = field == "RDP port" ? "3391" : "somebody.else"
            let save = try #require(form.setupViews.first { $0.identifier?.rawValue == "vm.save" } as? NSButton)
            save.performClick(nil)
            editor.orderOut(nil)
            try #require(changed.tile != old && !peers[index].disconnected)
            let menu = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Broadcast Mode…"))
            let sheet = try #require(window.attachedSheet)
            defer { window.endSheet(sheet) }
            #expect(buttons(changed.tile.label, in: sheet).isEmpty)
            #expect(!buttons(cards[1].tile.label, in: sheet).isEmpty)
        }
    }

    @Test func modifiedEscapeStopsBroadcastAndHonorsTheConfiguredZoomShortcut() async throws {
        try await withWorkspace(configure: { file in
            try WorkspaceSettingsStore(url: file).save(zoomHotkey: "ctrl+escape", macHotkey: "ctrl+opt+shift+m")
        }) { window in
            let cards = try broadcastCards(window)
            let peers = try cards.map { try attachReady($0, to: window) }
            try await chooseBroadcast(Array(cards.prefix(2)), in: window)
            #expect(try pressKey(53, "\u{1b}", in: window, flags: .control))
            #expect(cards.allSatisfy { !$0.broadcasting })
            #expect(cards[0].window === window && cards[1].window == nil && cards[2].window == nil)
            #expect(peers.flatMap(\.keys).isEmpty)
        }
    }

    @Test(arguments: ["q", ",", "f"])
    func applicationMenuShortcutsNeverReachFocusedOrBroadcastGuests(_ key: String) async throws {
        let flags: NSEvent.ModifierFlags = key == "f" ? [.control, .command] : .command
        let code: UInt16 = key == "q" ? 0x0c : key == "," ? 0x2b : 0x03
        try await withWorkspace { window in
            let cards = try broadcastCards(window)
            let peers = try cards.map { try attachReady($0, to: window) }
            for group in [false, true] {
                if group { try await chooseBroadcast(Array(cards.prefix(2)), in: window) }
                else { cards[0].focusButton.performClick(nil) }
                // Returning false allows AppKit to perform its menu action, including Quit.
                #expect(try !pressKey(code, key, in: window, flags: flags))
                try pressKey(code, key, in: window, type: .keyUp, flags: flags)
                try pressKey(55, "", in: window, type: .flagsChanged)
                #expect(cards.allSatisfy { !$0.broadcasting })
                #expect(peers.flatMap(\.keys).isEmpty)
            }
        }
        guard key != "," else { return }
        try await withWorkspace(configure: { file in
            try WorkspaceSettingsStore(url: file).save(zoomHotkey: key == "f" ? "ctrl+cmd+f" : "cmd+q",
                                                        macHotkey: "ctrl+opt+shift+m")
        }) { window in
            let title = key == "f" ? "Toggle Full Screen" : "Quit Sheprdr"
            let items = try #require(NSApp.mainMenu).items.compactMap(\.submenu).flatMap(\.items)
            #expect(items.first { $0.title == title }?.keyEquivalent == "")
            let cards = try broadcastCards(window)
            try attachReady(cards[0], to: window)
            cards[0].focusButton.performClick(nil)
            #expect(try pressKey(code, key, in: window, flags: flags))
            #expect(cards[1].window == nil)
        }
    }

    @Test(arguments: ["disconnect", "all", "remove", "workspace"])
    func disconnectingABroadcastTargetNeverRestartsItsClipboard(_ action: String) async throws {
        try await withWorkspace(configure: { file in
            let store = try WorkspaceSettingsStore(url: file)
            try store.save(clipboardMode: "shared")
            try store.saveWorkspace(name: "Single", tiles: ["omarchy"])
        }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let cards = try broadcastCards(window)
            let peers = try cards.map { card in
                try attachReady(card, to: window)
                let peer = RDPClipboardTests.Peer(card.tile.id)
                shell.attach(peer, profile: card.tile)
                return peer
            }
            shell.frames?.fire()
            try #require(peers.allSatisfy { $0.active })
            try await chooseBroadcast(Array(cards.prefix(2)), in: window)
            try #require(peers.allSatisfy { !$0.active && $0.activations == 1 })
            switch action {
            case "all":
                let view = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
                let item = try #require(view.item(withTitle: "Disconnect All"))
                view.performActionForItem(at: view.index(of: item))
            case "remove": cards[1].removeButton.performClick(nil)
            case "workspace": try #require(buttons("Single", in: window).first).performClick(nil)
            default: cards[1].primary.performClick(nil)
            }
            for (index, peer) in peers.enumerated() {
                if action == "all" || (action == "workspace" ? peer.target.id != "omarchy" : index == 1) {
                    #expect(!peer.active && peer.activations == 1)
                    #expect(peer.disconnects == 1)
                } else {
                    #expect(peer.active && peer.activations == 2)
                    #expect(peer.disconnects == 0)
                }
            }
        }
    }

    @Test func quitRequestsTransportStopBeforeTakingClipboardLocks() async throws {
        let peer = RDPClipboardTests.Peer("vm104")
        try await withWorkspace(configure: { file in
            try WorkspaceSettingsStore(url: file).save(clipboardMode: "shared")
        }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let card = try #require(broadcastCards(window).first { $0.tile.id == peer.target.id })
            shell.attach(peer, profile: card.tile)
            shell.frames?.fire()
            try #require(peer.active && peer.disconnectsWhenDeactivated == nil)
            shell.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            #expect(peer.disconnectsWhenDeactivated == 1)
            #expect(!peer.active && peer.disconnects == 1)
        }
    }

    @Test(arguments: [false, true])
    func quittingDuringBroadcastNeverRestartsClipboardSharing(shortcut: Bool) async throws {
        let peer = RDPClipboardTests.Peer("vm104")
        try await withWorkspace(configure: { file in
            try WorkspaceSettingsStore(url: file).save(clipboardMode: "shared")
        }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let cards = try broadcastCards(window)
            for card in cards { try attachReady(card, to: window) }
            let profile = try #require(cards.first { $0.tile.id == peer.target.id }?.tile)
            shell.attach(peer, profile: profile)
            shell.frames?.fire()
            try #require(peer.active)
            try await chooseBroadcast(cards.filter { $0.tile.id != peer.target.id }, in: window)
            try #require(!peer.active && peer.activations == 1)
            if shortcut {
                #expect(try !pressKey(0x0c, "q", in: window, flags: .command))
                #expect(!peer.active && peer.activations == 1)
            }
            shell.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            #expect(!peer.active && peer.activations == 1)
        }
        #expect(!peer.active && peer.activations == 1)
        #expect(peer.disconnects == 1)
    }
}
#endif
