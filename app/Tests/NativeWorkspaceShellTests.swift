#if canImport(CSheprdrRDP)
import AppKit
import Testing
@testable import SheprdrCompanion

@Suite(.serialized) @MainActor
struct NativeWorkspaceShellTests {
    private func withWorkspace(_ run: @MainActor (NSWindow) async throws -> Void) async throws {
        let app = NSApplication.shared
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("config.example.toml")
        let text = try String(contentsOf: source, encoding: .utf8).components(separatedBy: "\n")
            .filter { !$0.hasPrefix("ssh_target =") }.joined(separator: "\n")
            .replacingOccurrences(of: "~/.local/bin/cotal", with: "/usr/bin/false")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config.toml")
        try Data(text.utf8).write(to: file)
        let shell = try NativeWorkspace(store: WorkspaceSettingsStore(url: file))
        let notification = Notification(name: NSApplication.didFinishLaunchingNotification)
        shell.applicationDidFinishLaunching(notification)
        defer { shell.applicationWillTerminate(notification) }
        let window = try #require(app.windows.first { $0.title == "Sheprdr" })
        defer { window.orderOut(nil) }
        try await run(window)
    }

    private func buttons(_ title: String, in window: NSWindow) -> [NSButton] {
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        guard let root = window.contentView else { return [] }
        return descendants(root).compactMap { $0 as? NSButton }.filter { $0.title == title }
    }

    @Test func rejectedRDPLoginOffersFreshSignIn() async throws {
        try await withWorkspace { window in
            let content = try #require(window.contentView)
            let grid = try #require(content.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.kind == .rdp })
            for code: UInt32 in [0x00020014, 0x0002001B] {
                card.showEnded(RDPDesktopSession.connectionFailure(code))
                #expect(card.needsRDPSignIn)
                #expect(card.primary.title == "Sign In…")
                #expect(card.status.stringValue == "RDP sign-in failed.")
            }
            card.showEnded(RDPDesktopSession.connectionFailure(0x00020006))
            #expect(!card.needsRDPSignIn)
            #expect(card.primary.title == "Reconnect")
        }
    }

    @Test func titlebarButtonHidesAndRestoresSidebar() async throws {
        try await withWorkspace { window in
            let content = try #require(window.contentView)
            let sidebar = try #require(content.subviews.compactMap { $0 as? WorkspaceSidebar }.first)
            let grid = try #require(content.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let toggle = try #require(window.titlebarAccessoryViewControllers.compactMap { $0.view as? NSButton }
                .first { $0.accessibilityLabel() == "Hide Sidebar" })
            window.setContentSize(CGSize(width: 760, height: 530))
            content.layoutSubtreeIfNeeded()
            grid.layoutSubtreeIfNeeded()
            let initial = grid.frame
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let initialRightEdge = try #require(cards.map { $0.frame.maxX }.max())

            toggle.performClick(nil)
            content.layoutSubtreeIfNeeded()
            grid.layoutSubtreeIfNeeded()
            #expect(sidebar.isHidden)
            #expect(!toggle.isHiddenOrHasHiddenAncestor)
            #expect(toggle.accessibilityLabel() == "Show Sidebar")
            #expect(grid.frame.width >= initial.width + sidebar.frame.width)
            #expect(cards.contains { $0.frame.maxX > initialRightEdge })

            toggle.performClick(nil)
            content.layoutSubtreeIfNeeded()
            #expect(!sidebar.isHidden)
            #expect(toggle.accessibilityLabel() == "Hide Sidebar")
            #expect(grid.frame == initial)
            #expect(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard } == cards)
        }
    }

    @Test func sidebarAndTemporaryTileRemoval() async throws {
        try await withWorkspace { window in
            for size in [CGSize(width: 1080, height: 720), CGSize(width: 760, height: 530)] {
                window.setContentSize(size)
                let content = try #require(window.contentView)
                content.layoutSubtreeIfNeeded()
                let scroll = try #require(content.subviews.compactMap { $0 as? NativeGuestGrid }.first)
                scroll.layoutSubtreeIfNeeded()
                let cards = try #require(scroll.documentView?.subviews.compactMap { $0 as? NativeTileCard })
                #expect(cards.count == 3)
                for card in cards {
                    card.layoutSubtreeIfNeeded()
                    #expect(card.frame.width >= 275)
                    #expect((card.video?.frame.height ?? 0) >= 64)
                }
            }
            #expect(buttons("Remove", in: window).count == 3)
            let remove = try #require(buttons("Remove", in: window).first)
            remove.performClick(nil)
            #expect(buttons("Remove", in: window).count == 2)
            let restore = try #require(buttons("Add Back", in: window).first)
            restore.performClick(nil)
            #expect(buttons("Remove", in: window).count == 3)
        }
    }

    @Test(.enabled(if: CGSessionCopyCurrentDictionary() != nil, "Minimizing requires a graphical login."),
          arguments: [false, true])
    func minimizeAndRestore(fullscreen: Bool) async throws {
        try await withWorkspace { window in
            func waitFor(_ condition: () -> Bool) async throws {
                for _ in 0..<100 {
                    if condition() { return }
                    try await Task.sleep(for: .milliseconds(60))
                }
                try #require(condition())
            }
            if fullscreen {
                window.toggleFullScreen(nil)
                try await waitFor { window.styleMask.contains(.fullScreen) }
                // Wait for the entry animation before exercising a second transition.
                try await Task.sleep(for: .seconds(1))
            }
            let before = buttons("Remove", in: window)
            let button = try #require(buttons("Return to Mac", in: window).first)
            button.performClick(nil)
            try await waitFor { window.isMiniaturized }
            NSApp.unhide(nil)
            window.deminiaturize(nil)
            try await waitFor { !window.isMiniaturized && window.styleMask.contains(.fullScreen) == fullscreen }
            #expect(buttons("Remove", in: window) == before)
            if fullscreen { window.toggleFullScreen(nil) }
        }
    }
}
#endif
