#if canImport(CSheprdrRDP)
import AppKit
import Testing
@testable import SheprdrCompanion

extension NativeWorkspaceShellTests {
    @Test func keyboardJumpsScrollTheGuestIntoViewAndScrollingAwayReleasesCapture() async throws {
        try await withWorkspace(configure: { file in
            let store = try WorkspaceSettingsStore(url: file)
            for index in 2...5 { try store.save(profile: WorkspaceProfile(host: "127.0.0.\(index)")) }
        }) { window in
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
        }
    }
}
#endif
