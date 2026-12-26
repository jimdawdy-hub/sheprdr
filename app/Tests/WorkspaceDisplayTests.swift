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
}
#endif
