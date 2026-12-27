#if canImport(CSheprdrRDP)
import AppKit
import Testing
@testable import SheprdrCompanion

extension NativeWorkspaceShellTests {
    private func addFourDesktops(_ file: URL) throws {
        let store = try WorkspaceSettingsStore(url: file)
        for index in 2...5 { try store.save(profile: WorkspaceProfile(host: "127.0.0.\(index)")) }
    }

    @Test func keyboardJumpsScrollTheGuestIntoViewAndScrollingAwayReleasesCapture() async throws {
        try await withWorkspace(configure: addFourDesktops) { window in
            window.setContentSize(NSSize(width: 760, height: 530))
            let root = try #require(window.contentView as? WorkspaceContentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let menu = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            try #require(cards.count == 7)
            for card in cards { try attachReady(card, to: window) }
            root.layoutSubtreeIfNeeded()
            grid.layoutSubtreeIfNeeded()
            let last = cards[6]
            let video = try #require(last.video)
            try #require(video.visibleRect.isEmpty)
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Focus Desktop 7"))
            #expect(!video.visibleRect.isEmpty)
            #expect(root.focusedGuest?()?.id == last.tile.id)
            grid.contentView.scroll(to: .zero)
            #expect(video.visibleRect.isEmpty)
            #expect(root.focusedGuest?() == nil)
            #expect(!last.selected)
            grid.needsLayout = true
            grid.layoutSubtreeIfNeeded()
            #expect(grid.contentView.bounds.origin == .zero)

            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Hero + Filmstrip"))
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Focus Desktop 7"))
            try #require(root.focusedGuest?()?.id == last.tile.id)
            try #require(!video.visibleRect.isEmpty)
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Grid"))
            root.layoutSubtreeIfNeeded()
            grid.layoutSubtreeIfNeeded()
            #expect(!video.visibleRect.isEmpty)
            #expect(root.focusedGuest?()?.id == last.tile.id)
            #expect(last.selected)
        }
    }

    @Test(arguments: [true, false], ["Overview / Zoom", "Pop Out / Snap Back"])
    func scrolledGridActionsUseAVisibleDesktop(focusFirst: Bool, action: String) async throws {
        try await withWorkspace(configure: addFourDesktops) { window in
            window.setContentSize(NSSize(width: 760, height: 530))
            let root = try #require(window.contentView as? WorkspaceContentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let sidebar = try #require(root.subviews.compactMap { $0 as? WorkspaceSidebar }.first)
            let menu = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            let canvas = try #require(grid.documentView)
            let cards = canvas.subviews.compactMap { $0 as? NativeTileCard }
            try #require(cards.count == 7)
            let sessions = try cards.map { try attachReady($0, to: window) }
            for _ in 0..<100 where sidebar.states.count < 7 { try await Task.sleep(for: .milliseconds(20)) }
            try #require(cards.allSatisfy { sidebar.states[$0.tile.id] == "Connected" })
            root.layoutSubtreeIfNeeded()
            grid.layoutSubtreeIfNeeded()
            if focusFirst {
                cards[0].focusButton.performClick(nil)
                try #require(root.focusedGuest?() == sessions[0].target)
            }
            grid.contentView.scroll(to: NSPoint(x: 0, y: canvas.bounds.height - grid.contentView.bounds.height))
            try #require(cards[0].visibleRect.isEmpty && root.focusedGuest?() == nil && !cards[0].selected)
            let visible = try #require(cards.firstIndex { card in
                guard let video = card.video else { return false }
                return !video.visibleRect.intersection(video.bounds).isEmpty
            })

            menu.performActionForItem(at: menu.indexOfItem(withTitle: action))
            grid.layoutSubtreeIfNeeded()
            if action == "Overview / Zoom" {
                #expect(cards.filter { $0.window === window } == [cards[visible]])
                #expect(cards[visible].video?.visibleRect.isEmpty == false)
            } else {
                let owner = try #require(cards.first { $0.isDetached }?.window)
                defer { if owner.isVisible { owner.close() } }
                #expect(cards[visible].window === owner)
                let host = try #require(owner.contentView as? WorkspaceContentView)
                #expect(host.focusedGuest?() == sessions[visible].target)
                menu.performActionForItem(at: menu.indexOfItem(withTitle: action))
                #expect(!owner.isVisible && cards[visible].window === window)
            }
        }
    }

    @Test func headerPopOutTargetsItsOwnCardEvenWhenTheVideoIsClipped() async throws {
        try await withWorkspace(configure: addFourDesktops) { window in
            window.setContentSize(NSSize(width: 760, height: 530))
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let last = try #require(cards.last)
            root.layoutSubtreeIfNeeded()
            grid.layoutSubtreeIfNeeded()
            let bottom = last.frame.minY + last.popOutButton.frame.midY
            grid.contentView.scroll(to: NSPoint(x: 0, y: bottom - grid.contentView.bounds.height))
            try #require(!last.popOutButton.visibleRect.isEmpty)
            let video = try #require(last.video)
            try #require(video.visibleRect.intersection(video.bounds).isEmpty)
            last.popOutButton.performClick(nil)
            let owner = try #require(cards.first { $0.isDetached }?.window)
            defer { owner.close() }
            #expect(last.window === owner)
        }
    }

    @Test(.enabled("Needs a screen that fits the wide window") {
        await MainActor.run { (NSScreen.main?.frame.width ?? 0) >= 1320 }
    })
    func resizingAndResortingKeepTheFocusedGridDesktopVisible() async throws {
        try await withWorkspace(configure: addFourDesktops) { window in
            window.setContentSize(NSSize(width: 1320, height: 820))
            let root = try #require(window.contentView as? WorkspaceContentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let sidebar = try #require(root.subviews.compactMap { $0 as? WorkspaceSidebar }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            try #require(cards.count == 7)
            let sessions = try cards.map { try attachReady($0, to: window) }
            root.layoutSubtreeIfNeeded()
            grid.layoutSubtreeIfNeeded()
            let video = try #require(cards[3].video)
            cards[3].focusButton.performClick(nil)
            try #require(root.focusedGuest?() == sessions[3].target && !video.visibleRect.isEmpty)
            let previous = cards[3].frame
            window.setContentSize(NSSize(width: 760, height: 530))
            root.layoutSubtreeIfNeeded()
            grid.layoutSubtreeIfNeeded()
            #expect(cards[3].frame.minY > previous.minY)
            #expect(!video.visibleRect.isEmpty)
            #expect(root.focusedGuest?() == sessions[3].target)

            let last = try #require(cards[6].video)
            cards[6].focusButton.performClick(nil)
            try #require(!last.visibleRect.isEmpty && grid.contentView.bounds.minY > 0)
            for session in sessions.dropLast() { session.status = .connecting }
            for _ in 0..<100 where sidebar.states[cards[5].tile.id] != "Connecting" {
                try await Task.sleep(for: .milliseconds(20))
            }
            grid.layoutSubtreeIfNeeded()
            #expect(cards[6].frame.minY == 0)
            #expect(!last.visibleRect.isEmpty)
            #expect(root.focusedGuest?() == sessions[6].target)
        }
    }

    @Test func clickingAnUnpinnedSplitDoesNotSwapOrEvictTheOtherPane() async throws {
        try await withWorkspace { window in
            let root = try #require(window.contentView as? WorkspaceContentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let menu = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let sessions = try cards.map { try attachReady($0, to: window) }
            let sidebar = try #require(root.subviews.compactMap { $0 as? WorkspaceSidebar }.first)
            for _ in 0..<100 where sidebar.states.count < 3 { try await Task.sleep(for: .milliseconds(20)) }
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Focus Desktop 3"))
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "2-Up Split"))
            root.layoutSubtreeIfNeeded()
            grid.layoutSubtreeIfNeeded()
            let left = cards[2].frame
            let right = cards[0].frame
            try #require(left.minX == 0 && right.minX > 0)
            let click = GuestPointerEvent.button(.left, down: true, at: GuestPixel(x: 2, y: 2))
            cards[0].video?.onPointer?(click)
            grid.layoutSubtreeIfNeeded()
            #expect(root.focusedGuest?() == sessions[0].target)
            #expect(cards[2].window === window && cards[2].frame == left)
            #expect(cards[0].frame == right && cards[1].window == nil)
            #expect(sessions[0].pointers == [click])
            #expect(sessions[1].pointers.isEmpty && sessions[2].pointers.isEmpty)
            sessions[1].status = .disconnected
            for _ in 0..<100 where sidebar.states.count == 3 { try await Task.sleep(for: .milliseconds(20)) }
            grid.layoutSubtreeIfNeeded()
            #expect(cards[2].frame == left && cards[0].frame == right)
        }
    }

    @Test func shortcutModifiersHeldAcrossWindowChangesNeverLeakToTheGuest() async throws {
        try await withWorkspace { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let content = try #require(window.contentView as? WorkspaceContentView)
            let grid = try #require(content.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let first = try attachReady(cards[0], to: window)
            let second = try attachReady(cards[1], to: window)
            cards[0].focusButton.performClick(nil)
            @MainActor func send(_ owner: NSWindow, _ code: UInt16, _ flags: NSEvent.ModifierFlags,
                                 _ key: String, _ type: NSEvent.EventType = .keyDown) throws {
                let event = try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                    timestamp: 0, windowNumber: owner.windowNumber, context: nil, characters: key,
                    charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
                _ = shell.keyboard(event)
            }
            try send(window, 0x37, .command, "", .flagsChanged)
            try send(window, 0x3b, [.control, .command], "", .flagsChanged)
            try send(window, 0x23, [.control, .command], "p")
            let other = try #require(cards[0].window)
            try #require(other !== window)
            defer { other.close() }
            try send(other, 0x23, [.control, .command], "p", .keyUp)
            try send(other, 0x04, [.control, .command], "h")
            try send(other, 0x04, [.control, .command], "h", .keyUp)
            let control = window.titlebarAccessoryViewControllers.compactMap { $0.view as? NSSegmentedControl }.first
            #expect(control?.selectedSegment == 1)
            try send(other, 0x3b, .command, "", .flagsChanged)
            try send(other, 0x13, .command, "2")
            #expect(content.focusedGuest?() == second.target)
            try send(window, 0x13, .command, "2", .keyUp)
            try send(window, 0x37, [], "", .flagsChanged)
            #expect(first.keys.isEmpty && second.keys.isEmpty)
            try send(other, 0x00, [], "a")
            #expect(second.keys.isEmpty)
            #expect(content.focusedGuest?() == nil)
        }
    }

    @Test func sidebarRevealsTheConnectingCardBeforeShowingSignIn() async throws {
        try await withWorkspace { window in
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let menu = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            try #require(cards[1].tile.kind == .rdp && cards[1].tile.username == nil)
            var reveals: [Bool] = []
            let isPresented: @MainActor @Sendable () -> Bool = { cards[1].window === window && !cards[1].isThumbnail }
            let cancel = Timer(timeInterval: 0.15, repeats: true) { _ in
                MainActor.assumeIsolated {
                    if NSApp.modalWindow != nil {
                        reveals.append(isPresented())
                    }
                    NSApp.abortModal()
                }
            }
            RunLoop.main.add(cancel, forMode: .modalPanel)
            defer { cancel.invalidate() }
            for layout in ["Hero + Filmstrip", "Overview / Zoom"] {
                menu.performActionForItem(at: menu.indexOfItem(withTitle: "Focus Desktop 1"))
                menu.performActionForItem(at: menu.indexOfItem(withTitle: layout))
                let host = try #require(buttons(cards[1].tile.label, in: window).first)
                host.performClick(nil)
            }
            #expect(reveals == [true, true])
        }
    }

    @Test func clickingAPartiallyClippedDesktopKeepsThePointerOverTheSamePixel() async throws {
        try await withWorkspace(configure: addFourDesktops) { window in
            window.setContentSize(NSSize(width: 760, height: 530))
            let root = try #require(window.contentView as? WorkspaceContentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let canvas = try #require(grid.documentView)
            let card = try #require(canvas.subviews.compactMap { $0 as? NativeTileCard }.first)
            let session = try attachReady(card, to: window)
            root.layoutSubtreeIfNeeded()
            grid.layoutSubtreeIfNeeded()
            grid.contentView.scroll(to: NSPoint(x: 0, y: 64))
            let video = try #require(card.video)
            let before = grid.contentView.bounds.origin
            try #require(before.y > 0 && !video.visibleRect.isEmpty)
            let click = GuestPointerEvent.button(.left, down: true, at: GuestPixel(x: 4, y: 4))
            video.onPointer?(click)
            #expect(grid.contentView.bounds.origin == before)
            #expect(session.pointers == [click] && root.focusedGuest?() == session.target)
        }
    }
}
#endif
