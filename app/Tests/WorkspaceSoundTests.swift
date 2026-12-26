#if canImport(CSheprdrRDP)
import AppKit
import Testing
@testable import SheprdrCompanion

extension NativeWorkspaceShellTests {
    @Test(.enabled(if: CGSessionCopyCurrentDictionary() != nil, "Requires a graphical login."))
    func tileAudioRequiresALiveVisibleOptedInConnectionAndResetsOnDisconnect() async throws {
        try await withWorkspace { window in
            window.level = .floating
            window.orderFrontRegardless()
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let rdp = cards[0], sunshine = cards[2]
            let first = try attachReady(rdp, to: window)
            let second = try attachReady(sunshine, to: window, transport: .moonlight)
            for _ in 0..<120 where sunshine.video?.isVisibleForPresentation != true {
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(rdp.video?.isVisibleForPresentation == true && sunshine.video?.isVisibleForPresentation == true)
            shell.frames?.fire()
            #expect(!rdp.audible && !sunshine.audible)
            #expect(first.audioEvents.isEmpty && second.audioEvents.isEmpty)
            rdp.speakerButton.performClick(nil)
            shell.frames?.fire()
            #expect(first.audioEvents == [true] && second.audioEvents.isEmpty)
            #expect(rdp.audible && !sunshine.audible)
            sunshine.speakerButton.performClick(nil)
            shell.frames?.fire()
            #expect(second.audioEvents == [true] && sunshine.audible)
            rdp.speakerButton.performClick(nil)
            shell.frames?.fire()
            #expect(first.audioEvents == [true, false] && !rdp.audible)
            rdp.zoomButton.performClick(nil)
            shell.frames?.fire()
            #expect(second.audioEvents == [true, false] && !sunshine.audible)
            rdp.zoomButton.performClick(nil)
            root.layoutSubtreeIfNeeded()
            shell.frames?.fire()
            #expect(second.audioEvents == [true, false, true] && sunshine.audible)
            shell.workspaceEvents.post(name: NSWorkspace.willSleepNotification, object: nil)
            #expect(!sunshine.audible && second.audioEvents.last == false)
            shell.workspaceEvents.post(name: NSWorkspace.didWakeNotification, object: nil)
            shell.frames?.fire()
            #expect(sunshine.audible && second.audioEvents.last == true)
            sunshine.primary.performClick(nil)
            #expect(!sunshine.audible && second.audioEvents.last == false)
            let replacement = try attachReady(sunshine, to: window, generation: 2, transport: .moonlight)
            shell.frames?.fire()
            #expect(!sunshine.audible && replacement.audioEvents.isEmpty)
        }
    }

    @Test(.enabled(if: CGSessionCopyCurrentDictionary() != nil, "Requires a graphical login."),
          arguments: ["failed", "replace", "quit"])
    func audioPermissionCannotFollowAFailedOrReplacedConnectionOrSurviveQuit(_ reason: String) async throws {
        var previous: ReadySession?
        try await withWorkspace { window in
            window.level = .floating
            window.orderFrontRegardless()
            let shell = try #require(window.delegate as? NativeWorkspace)
            let content = try #require(window.contentView)
            let grid = try #require(content.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.kind == .rdp })
            let peer = try attachReady(card, to: window)
            previous = peer
            for _ in 0..<120 where card.video?.isVisibleForPresentation != true {
                try await Task.sleep(for: .milliseconds(20))
            }
            card.speakerButton.performClick(nil)
            try #require(card.audible && peer.audioEvents == [true])
            if reason == "quit" { return }
            if reason == "failed" {
                peer.status = .failed("No route")
                shell.frames?.fire()
                #expect(!card.audible)
            }
            let replacement = try attachReady(card, to: window, generation: 2)
            shell.frames?.fire()
            #expect(!card.audible && replacement.audioEvents.isEmpty)
            card.speakerButton.performClick(nil)
            #expect(replacement.audioEvents == [true])
        }
        #expect(previous?.audioEvents == [true, false])
    }

    @Test(.enabled(if: CGSessionCopyCurrentDictionary() != nil, "Requires a graphical login."))
    func workspaceAudioFollowsOnlyTheFocusedTileWhenExplicitlyEnabled() async throws {
        var file: URL?
        try await withWorkspace(configure: { file = $0 }) { window in
            window.level = .floating
            window.orderFrontRegardless()
            let url = try #require(file)
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView as? WorkspaceContentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let first = try attachReady(cards[0], to: window)
            let second = try attachReady(cards[1], to: window)
            let manual = try attachReady(cards[2], to: window, transport: .moonlight)
            for _ in 0..<120 where cards[2].video?.isVisibleForPresentation != true {
                try await Task.sleep(for: .milliseconds(20))
            }
            @MainActor func toggle(_ expected: NSControl.StateValue) throws {
                let menu = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
                let item = try #require(menu.item(withTitle: "Audio Follows Focus"))
                #expect(item.state == expected)
                menu.performActionForItem(at: menu.index(of: item))
            }
            cards[0].focusButton.performClick(nil)
            #expect(first.audioEvents.isEmpty && second.audioEvents.isEmpty)
            cards[2].speakerButton.performClick(nil)
            #expect(manual.audioEvents == [true])
            try toggle(.off)
            #expect(!cards[2].audible && manual.audioEvents == [true, false])
            #expect(try WorkspaceSettingsStore(url: url).config.window.followFocusAudio == true)
            #expect(root.focusedGuest?() == first.target)
            #expect(first.audioEvents == [true] && second.audioEvents.isEmpty)
            cards[1].focusButton.performClick(nil)
            #expect(first.audioEvents == [true, false] && second.audioEvents == [true])
            cards[1].speakerButton.performClick(nil)
            shell.frames?.fire()
            #expect(!cards[1].audible && !cards[0].audible)
            cards[0].speakerButton.performClick(nil)
            #expect(root.focusedGuest?() == first.target)
            #expect(cards[0].audible && !cards[1].audible)
            shell.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
            #expect(cards.allSatisfy { !$0.audible })
            cards[1].focusButton.performClick(nil)
            #expect(cards[1].audible)
            try toggle(.on)
            #expect(try WorkspaceSettingsStore(url: url).config.window.followFocusAudio == false)
            #expect(cards.allSatisfy { !$0.audible })
            cards[0].focusButton.performClick(nil)
            #expect(cards.allSatisfy { !$0.audible })
        }
    }
}
#endif
