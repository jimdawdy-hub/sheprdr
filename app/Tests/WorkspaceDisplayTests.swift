#if canImport(CSheprdrRDP)
import AppKit
import Testing
@testable import SheprdrCompanion

extension NativeWorkspaceShellTests {
    @Test(.enabled(if: CGSessionCopyCurrentDictionary() != nil, "Requires a graphical login."))
    func coalescedPresentationReadsOnlyNewVisibleDesktopRevisions() async throws {
        try await withWorkspace { window in
            window.level = .floating
            window.orderFrontRegardless()
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.kind == .rdp })
            let video = try #require(card.video)
            let shell = try #require(window.delegate as? NativeWorkspace)
            #expect(shell.frames == nil)
            for _ in 0..<120 where !video.isVisibleForPresentation { try await Task.sleep(for: .milliseconds(20)) }
            try #require(video.isVisibleForPresentation)
            let session = try attachReady(card, to: window)
            session.status = .connecting
            try await Task.sleep(for: .milliseconds(150))
            #expect(shell.frames?.timeInterval == 0.05)
            session.status = .ready
            try await Task.sleep(for: .milliseconds(800))
            #expect(session.presentations == 1)
            let count = session.revisionReads
            try await Task.sleep(for: .milliseconds(550))
            let idleReads = session.revisionReads - count
            #expect((1...10).contains(idleReads))
            session.revision = 8
            for _ in 0..<60 where session.presentations < 2 { try await Task.sleep(for: .milliseconds(10)) }
            #expect(session.presentations == 2)
            let fresh = session.revisionReads
            #expect(shell.frames?.timeInterval == 1.0 / 60)
            try await Task.sleep(for: .milliseconds(300))
            #expect(session.revisionReads - fresh >= 7)
            window.orderOut(nil)
            session.revision = 9
            try await Task.sleep(for: .milliseconds(600))
            #expect(session.presentations == 2)
            window.orderFrontRegardless()
            for _ in 0..<90 where session.presentations < 3 { try await Task.sleep(for: .milliseconds(15)) }
            #expect(session.presentations == 3)
            let next = try attachReady(card, to: window, generation: 9)
            next.revision = 9
            try await Task.sleep(for: .milliseconds(320))
            #expect(next.presentations == 1)
            card.primary.performClick(nil)
            #expect(shell.frames == nil)
        }
    }

    @Test(.enabled(if: CGSessionCopyCurrentDictionary() != nil, "Requires a graphical login."))
    func enlargedRDPUsesSettledBackingPixelsAndHonorsFixedProfiles() async throws {
        try await withWorkspace(configure: { file in
            let store = try WorkspaceSettingsStore(url: file)
            var fixed = WorkspaceProfile(tile: try #require(store.config.tiles.first { $0.id == "vm104" }))
            fixed.dynamicResolution = false
            try store.save(profile: fixed)
        }) { window in
            window.level = .floating
            window.orderFrontRegardless()
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let dynamic = try attachReady(cards[0], to: window)
            let fixed = try attachReady(cards[1], to: window)
            let video = try #require(cards[0].video)
            let menu = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            @MainActor func pixels() -> CGSize {
                let bounds = video.convertToBacking(video.bounds)
                return CGSize(width: Int(bounds.width.rounded()) & ~1, height: Int(bounds.height.rounded()))
            }
            try await Task.sleep(for: .milliseconds(650))
            #expect(dynamic.resizes.isEmpty && fixed.resizes.isEmpty)
            cards[0].zoomButton.performClick(nil)
            try await Task.sleep(for: .milliseconds(120))
            #expect(dynamic.resizes.isEmpty)
            try await Task.sleep(for: .milliseconds(650))
            #expect(dynamic.resizes == [pixels()])
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Hero + Filmstrip"))
            try await Task.sleep(for: .milliseconds(760))
            #expect(dynamic.resizes.count == 2 && dynamic.resizes.last == pixels())
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Focus Desktop 2"))
            try await Task.sleep(for: .milliseconds(700))
            #expect(cards[0].isThumbnail && dynamic.resizes.count == 2 && fixed.resizes.isEmpty)
            cards[0].popOutButton.performClick(nil)
            let other = try #require(cards[0].window)
            try #require(other !== window)
            defer { other.close() }
            other.level = .floating
            other.orderFrontRegardless()
            for width in [610, 710, 811] {
                other.setContentSize(.init(width: width, height: 502))
                try await Task.sleep(for: .milliseconds(65))
            }
            try await Task.sleep(for: .milliseconds(820))
            #expect(dynamic.resizes.count == 3 && dynamic.resizes.last == pixels())
        }
    }
}
#endif
