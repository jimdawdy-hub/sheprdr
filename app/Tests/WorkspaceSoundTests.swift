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
}
#endif
