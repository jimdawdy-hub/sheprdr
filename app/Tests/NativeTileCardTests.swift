#if canImport(CSheprdrRDP)
import AppKit
import Testing
@testable import SheprdrCompanion

@MainActor
private func testCard(kind: WorkspaceConfig.Kind = .rdp, ssh: Bool = false) throws -> NativeTileCard {
    _ = NSApplication.shared
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store = try WorkspaceSettingsStore(url: url)
    var profile = WorkspaceProfile(host: "127.0.0.1", kind: kind)
    profile.label = "Workbench"
    if ssh { profile.sshTarget = "guest@127.0.0.1" }
    let card = try NativeTileCard(tile: store.preview(profile: profile))
    card.frame = NSRect(x: 0, y: 0, width: 275, height: 205)
    card.layoutSubtreeIfNeeded()
    return card
}

extension NativeWorkspaceShellTests {
    @Test(.enabled(if: CGSessionCopyCurrentDictionary() != nil, "Requires a graphical login."))
    func tileCardCanSkipAnUnchangedFrameWithoutLosingTheDesktop() async throws {
        let card = try testCard()
        let video = try #require(card.video)
        let window = NSWindow(contentRect: card.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = card
        window.level = .floating
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        for _ in 0..<100 where !video.isVisibleForPresentation {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(video.isVisibleForPresentation)
        let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        video.presentRDP(try #require(context.makeImage()), revision: 1)
        let session = ReadySession()
        card.showReady(session, present: false)
        #expect(session.presentations == 0)
        #expect(card.hasLiveDesktop)
        #expect(card.status.stringValue == "Connected")
        card.showReady(session)
        #expect(session.presentations == 1)
    }
}

@Test @MainActor func tileCardShowsActivityOnlyForTheLiveDesktopInItsFixedFooter() throws {
    let card = try testCard()
    let session = NativeWorkspaceShellTests.ReadySession()
    let originalFrame = card.video?.frame
    card.showConnecting()
    card.activity = "Active"
    card.showReady(session, present: false)
    #expect(card.status.stringValue == "Waiting for desktop image…")
    card.hasLiveDesktop = true
    card.showReady(session, present: false)
    #expect(card.status.stringValue == "Connected · Active")
    card.activity = "Idle 127m"
    card.layoutSubtreeIfNeeded()
    #expect(card.status.stringValue == "Connected · Idle 127m")
    #expect(card.status.toolTip == card.status.stringValue)
    #expect(card.video?.frame == originalFrame)
    card.showEnded(.failed("Timed out."))
    #expect(card.activity.isEmpty)
    #expect(card.status.toolTip == "Timed out.")
    card.showConnecting()
    card.hasLiveDesktop = true
    card.showReady(session, present: false)
    #expect(card.status.stringValue == "Connected")
}

@Test @MainActor func tileCardScreenshotToastReplacesAnEarlierPasteError() throws {
    let card = try testCard()
    card.hasLiveDesktop = true
    card.showPasteError("Paste failed")
    card.layoutSubtreeIfNeeded()
    let error = try #require(card.subviews.compactMap { $0 as? NSTextField }.first {
        $0.stringValue == "Paste failed"
    })
    try #require(card.status.isHidden && !error.isHidden)

    card.showToast("Screenshot copied")
    card.layoutSubtreeIfNeeded()
    #expect(!card.status.isHidden)
    #expect(card.status.stringValue == "Screenshot copied")
    #expect(card.status.toolTip == "Screenshot copied")
    #expect(error.isHidden && error.toolTip == nil)
    card.showEnded(.disconnected)
}

@Test @MainActor func tileCardToastYieldsToErrorsAndRestoresCurrentActivity() async throws {
    let card = try testCard()
    let ended = try testCard()
    let session = NativeWorkspaceShellTests.ReadySession()
    for tile in [card, ended] {
        tile.hasLiveDesktop = true
        tile.showReady(session)
        tile.showToast("Screenshot copied")
        tile.activity = "Idle 2m"
        tile.showReady(session, present: false)
        #expect(tile.status.stringValue == "Screenshot copied")
        #expect(tile.status.toolTip == "Screenshot copied")
        #expect(tile.video?.isHidden == false)
    }
    ended.showEnded(.failed("Connection lost."))
    ended.showToast("Late copy")
    #expect(ended.status.stringValue == "Connection lost.")
    card.showPasteError("Paste failed")
    card.layoutSubtreeIfNeeded()
    #expect(card.status.isHidden)
    #expect(card.subviews.contains { !$0.isHidden && ($0 as? NSTextField)?.stringValue == "Paste failed" })
    card.showPasteError(nil)
    card.layoutSubtreeIfNeeded()
    #expect(!card.status.isHidden)
    for _ in 0..<100 where card.status.stringValue == "Screenshot copied" {
        try await Task.sleep(for: .milliseconds(50))
    }
    #expect(card.status.stringValue == "Connected · Idle 2m")
    #expect(card.status.toolTip == card.status.stringValue)
    #expect(ended.status.toolTip == "Connection lost.")
}

@Test @MainActor func tileCardDescribesNativeRDPClipboardIndependentlyOfSSH() throws {
    let card = try testCard()
    let ssh = try testCard(ssh: true)
    let sunshine = try testCard(kind: .moonlight, ssh: true)
    func checkRDPTooltip(_ card: NativeTileCard) throws {
        let hint = try #require(card.sendClipboard.toolTip?.lowercased())
        #expect(hint.contains("two-way") && hint.contains("text") && hint.contains("image"))
        #expect(!hint.contains("ssh") && !hint.contains("helper"))
    }
    try checkRDPTooltip(card)
    try checkRDPTooltip(ssh)
    card.hasLiveDesktop = true
    card.updateClipboard(state: "connected")
    try checkRDPTooltip(card)
    card.updateProfile(ssh.tile, pendingReconnect: false)
    #expect(card.sendClipboard.isEnabled)
    for state in ["focused", "sent", "no_text", "send_failed", "invalid_clipboard_data",
                  "clipboard_unavailable", "helper_unavailable", "unavailable"] {
        card.updateClipboard(state: state)
        try checkRDPTooltip(card)
    }
    #expect(!card.sendClipboard.isEnabled)
    card.updateProfile(sunshine.tile, pendingReconnect: false)
    #expect(card.sendClipboard.toolTip == "Connecting clipboard…")
    card.updateClipboard(state: "unavailable")
    #expect(card.sendClipboard.toolTip?.contains("SSH") == true)
}

@Test @MainActor func tileCardHasAUniformDarkFrameAtMinimumGridSize() throws {
    let rdp = try testCard()
    let sunshine = try testCard(kind: .moonlight, ssh: true)
    let frame = try #require(rdp.video?.frame)
    #expect(sunshine.video?.frame == frame)
    #expect(frame.width >= 265 && frame.height >= 137)
    #expect(rdp.appearance?.name == .darkAqua)
    let layer = try #require(rdp.layer)
    #expect(layer.cornerRadius >= 6)
    #expect(layer.borderWidth > 0 && layer.borderWidth <= 1)
    rdp.selected = true
    #expect(layer.borderWidth == 2)
    rdp.selected = false
    #expect(layer.borderWidth <= 1)
    #expect(sunshine.removeButton.title == "Remove")
    #expect(sunshine.removeButton.imagePosition == .imageOnly)
    #expect(!sunshine.removeButton.isHidden)
    #expect(sunshine.sendClipboard.imagePosition == .imageOnly)
    #expect(sunshine.sendClipboard.toolTip != nil)
    sunshine.hasLiveDesktop = true
    sunshine.updateClipboard(state: "connected")
    #expect(sunshine.sendClipboard.isEnabled)
    sunshine.updateClipboard(state: "unavailable")
    #expect(!sunshine.sendClipboard.isEnabled)
    sunshine.showPasteError("Paste failed")
    sunshine.layoutSubtreeIfNeeded()
    #expect(sunshine.video?.frame == frame)
}

@Test @MainActor func tileCardKeepsActionsInBoundsAndPresentsFailureDetails() throws {
    let card = try testCard(kind: .moonlight)
    #expect(card.subviews.contains { ($0 as? NSTextField)?.stringValue == "SUNSHINE" })
    #expect(card.doctorButton.isHidden)
    card.showEnded(.failed("Connection refused."))
    card.layoutSubtreeIfNeeded()
    #expect(!card.doctorButton.isHidden)
    #expect(card.status.toolTip == "Connection refused.")
    #expect(card.primary.title == "Reconnect")
    let actions = [card.zoomButton, card.sendClipboard, card.popOutButton, card.doctorButton, card.primary,
                   card.removeButton, card.focusButton]
    for button in actions where !button.isHidden {
        #expect(card.bounds.contains(button.frame))
        #expect(button.frame.width >= 18)
        #expect(!actions.contains { !$0.isHidden && button !== $0 && button.frame.intersects($0.frame) })
    }
    card.isDetached = true
    #expect(card.popOutButton.toolTip?.contains("Return") == true)
    card.showEnded(.signInRequired)
    #expect(!card.doctorButton.isHidden)
    #expect(card.needsRDPSignIn)
    #expect(card.status.stringValue == "RDP sign-in failed.")
    card.showConnecting()
    #expect(card.doctorButton.isHidden)
    #expect(!card.needsRDPSignIn)
    card.isThumbnail = true
    card.frame = NSRect(x: 0, y: 0, width: 180, height: 120)
    card.layoutSubtreeIfNeeded()
    let video = try #require(card.video)
    #expect(video.frame.height >= 84)
    #expect(video.frame.minY >= 24)
    #expect(card.primary.isHidden)
    #expect(card.subviews.filter { !$0.isHidden }.allSatisfy { card.bounds.contains($0.frame) })
}

@Test @MainActor func tileCardKeepsAlertsAndTrustActionsInsideResizedCards() throws {
    let card = try testCard()
    card.updateProfile(card.tile, pendingReconnect: true)
    card.showEnded(.failed("The RDP host refused the connection. Check the address and port."))
    card.showPasteError("Clipboard unavailable")
    card.layoutSubtreeIfNeeded()
    card.isThumbnail = true
    card.frame.size = NSSize(width: 180, height: 120)
    card.layoutSubtreeIfNeeded()
    #expect(card.subviews.filter { !$0.isHidden }.allSatisfy { card.bounds.contains($0.frame) })
    card.showConnecting()
    card.showTrustRequest(for: card.tile, fingerprint: String(repeating: "ab12", count: 16))
    card.layoutSubtreeIfNeeded()
    #expect(card.trustButton.isHidden)
    card.isThumbnail = false
    card.frame.size = NSSize(width: 275, height: 205)
    card.layoutSubtreeIfNeeded()
    #expect(!card.trustButton.isHidden)
    let video = try #require(card.video)
    #expect(video.frame.contains(card.trustButton.frame))
    let question = try #require(card.subviews.compactMap { $0 as? NSTextField }.first {
        $0.stringValue.contains("127.0.0.1:3389")
    })
    #expect(!question.isHidden)
    #expect(video.frame.contains(question.frame))
    #expect(question.frame.maxY <= card.trustButton.frame.minY)
    #expect(question.frame.height >= question.intrinsicContentSize.height)
    card.hideTrustRequest()
    #expect(card.trustButton.isHidden)
    #expect(question.isHidden)
}

@Test @MainActor func tileCardBuildsMenusOnDemandForOverflowAndContextClicks() throws {
    let card = try testCard()
    let more = try #require(card.subviews.compactMap { $0 as? NSButton }.first { $0.title == "More" })
    var menus = 0
    card.makeMenu = {
        menus += 1
        return NSMenu(title: "Menu \(menus)")
    }
    let rightClick = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [],
        timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    #expect(card.menu(for: rightClick)?.title == "Menu 1")
    more.performClick(nil)
    #expect(menus == 2)
    #expect(card.menu(for: rightClick)?.title == "Menu 3")
    for button in [card.zoomButton, card.sendClipboard, card.popOutButton, more, card.removeButton, card.doctorButton] {
        #expect(button.image != nil)
        #expect(button.imagePosition == .imageOnly)
        #expect(button.toolTip != nil)
    }
    #expect(more.frame.minX >= card.popOutButton.frame.maxX)
    #expect(more.frame.maxX <= card.bounds.maxX)
}

@Test @MainActor func tileCardIncludesAgentStatusOnlyWhenAssigned() throws {
    let card = try testCard(kind: .moonlight)
    let base = card.subviews
    let agents = [CotalRosterCard(name: "studio", status: "busy", activity: "Rendering", unmapped: false),
                  CotalRosterCard(name: "office", status: "idle", activity: nil, unmapped: false)]
    card.showAgents([], stale: false)
    #expect(card.subviews == base)
    card.showAgents(agents, stale: false)
    card.layoutSubtreeIfNeeded()
    let heading = try #require(base.compactMap { $0 as? NSTextField }.first { $0.stringValue == card.tile.label })
    let pill = try #require(card.subviews.compactMap { $0 as? NSTextField }.first { !base.contains($0) })
    #expect(pill.stringValue.contains("busy"))
    #expect(pill.toolTip?.contains("office") == true)
    #expect(pill.toolTip?.contains("Rendering") == true)
    #expect(pill.frame.width >= 32)
    #expect(!pill.frame.intersects(heading.frame))
    #expect(heading.frame.width >= 32)
    #expect(!pill.frame.intersects(card.zoomButton.frame))
    card.showAgents(agents, stale: true)
    #expect(pill.stringValue.contains("Stale"))
    card.showAgents([], stale: false)
    #expect(card.subviews == base)
}

@Test(.enabled(if: CGSessionCopyCurrentDictionary() != nil, "Requires a graphical login."))
@MainActor func tileCardDoubleClickEditsOnlyTheTitleAndCommitsOnce() throws {
    let card = try testCard()
    let window = NSWindow(contentRect: card.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = card
    defer { window.orderOut(nil) }
    var labels: [String] = []
    card.onRename = { labels.append($0) }
    let title = try #require(card.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == card.tile.label })
    func begin() throws -> NSTextView {
        let point = NSPoint(x: title.frame.midX, y: title.frame.midY)
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: card.convert(point, to: nil),
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 2, pressure: 1))
        let hit = try #require(card.hitTest(card.convert(point, to: card.superview)))
        hit.mouseDown(with: click)
        return try #require(window.firstResponder as? NSTextView)
    }
    let editor = try begin()
    editor.string = "  Build Mac  "
    window.makeFirstResponder(nil)
    #expect(labels == ["Build Mac"])
    #expect(!title.isEditable)
    let blank = try begin()
    blank.string = "  "
    window.makeFirstResponder(nil)
    #expect(labels == ["Build Mac"])
    #expect(title.stringValue == card.tile.label)
    let cancelled = try begin()
    cancelled.string = "Dismissed"
    cancelled.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    #expect(labels == ["Build Mac"])
    #expect(!title.isEditable)
    #expect(title.stringValue == card.tile.label)
}

@MainActor
private final class TileDrop: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard.withUniqueName()
    var draggingSource: Any?
    var draggingDestinationWindow: NSWindow?
    let draggingSourceOperationMask: NSDragOperation = .move
    let draggingLocation = NSPoint.zero
    let draggedImageLocation = NSPoint.zero
    nonisolated var draggedImage: NSImage? { nil }
    let draggingSequenceNumber = 1
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight = .none
    func resetSpringLoading() {}
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?,
        classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

@Test @MainActor func tileCardReordersOnlyFromAnotherLocalCardWithMatchingIdentifier() throws {
    let target = try testCard()
    let source = try testCard(kind: .moonlight)
    let drop = TileDrop()
    defer { drop.draggingPasteboard.releaseGlobally() }
    var moved: [String] = []
    target.onReorder = { moved.append($0) }
    let type = try #require(target.registeredDraggedTypes.first { $0.rawValue.hasSuffix(".tile-id") })
    drop.draggingPasteboard.setString(source.tile.id, forType: type)
    #expect(target.draggingEntered(drop).isEmpty)
    #expect(!target.performDragOperation(drop))
    drop.draggingSource = target
    #expect(!target.performDragOperation(drop))
    drop.draggingSource = source
    #expect(target.draggingEntered(drop) == .move)
    #expect(target.performDragOperation(drop))
    drop.draggingPasteboard.clearContents()
    drop.draggingPasteboard.setString("different", forType: type)
    #expect(!target.performDragOperation(drop))
    #expect(moved == [source.tile.id])
}
#endif
