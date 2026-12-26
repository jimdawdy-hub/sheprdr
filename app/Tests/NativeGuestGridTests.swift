#if canImport(CSheprdrRDP)
import AppKit
import Testing
@testable import SheprdrCompanion

@MainActor
private func filmstripFixture(count: Int) throws -> (NSWindow, NativeGuestGrid, [NativeTileCard]) {
    _ = NSApplication.shared
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store = try WorkspaceSettingsStore(url: file)
    let cards = try (0..<count).map { index in
        var profile = WorkspaceProfile(host: "127.0.0.1")
        profile.label = "Desktop \(index)"
        return try NativeTileCard(tile: store.preview(profile: profile))
    }
    let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 510, height: 480),
                          styleMask: [.titled], backing: .buffered, defer: false)
    let grid = NativeGuestGrid()
    window.contentView = grid
    grid.show(cards, mode: .hero)
    grid.layoutSubtreeIfNeeded()
    return (window, grid, cards)
}

@Test @MainActor func filmstripScrollsIndependentlyAndReusesCardsAcrossModes() throws {
    let (window, grid, cards) = try filmstripFixture(count: 12)
    defer { window.orderOut(nil) }
    let canvas = try #require(grid.documentView)
    let main = cards[0]
    let heroFrame = main.frame
    #expect(main.superview === canvas && !main.isThumbnail)
    #expect(canvas.bounds.size == grid.contentView.bounds.size)
    #expect(cards.dropFirst().allSatisfy { $0.window === window && $0.isThumbnail })
    let scroll = try #require(canvas.subviews.compactMap { $0 as? NSScrollView }.first)
    let row = try #require(scroll.documentView)
    #expect(scroll.hasHorizontalScroller && !scroll.hasVerticalScroller)
    #expect(canvas.bounds.contains(scroll.frame))
    #expect(!main.frame.intersects(scroll.frame))
    #expect(cards.dropFirst().allSatisfy { $0.superview === row && row.bounds.contains($0.frame) })
    let last = try #require(cards.last)
    #expect(last.visibleRect.isEmpty)
    last.scrollToVisible(last.bounds)
    grid.layoutSubtreeIfNeeded()
    #expect(scroll.contentView.bounds.origin.x > 0)
    #expect(!last.visibleRect.isEmpty)
    #expect(main.frame == heroFrame)
    #expect(grid.contentView.bounds.origin == .zero)

    let selected = [last, main, cards[1]]
    grid.show(selected, mode: .hero)
    grid.layoutSubtreeIfNeeded()
    #expect(last.superview === canvas && !last.isThumbnail)
    #expect(!main.visibleRect.isEmpty && main.isThumbnail)
    #expect(scroll.contentView.bounds.origin == .zero)
    #expect(cards[4].window == nil && !cards[4].isThumbnail)
    grid.show([main, last], mode: .split)
    grid.layoutSubtreeIfNeeded()
    #expect(main.superview === canvas && last.superview === canvas)
    #expect(cards.allSatisfy { !$0.isThumbnail })
    #expect(scroll.window == nil)
    grid.show(cards, mode: .grid)
    grid.layoutSubtreeIfNeeded()
    #expect(cards.allSatisfy { $0.superview === canvas })
    cards.last?.scrollToVisible(last.bounds)
    grid.show(cards, mode: .hero)
    grid.layoutSubtreeIfNeeded()
    #expect(grid.contentView.bounds.origin == .zero)
    #expect(main.visibleRect == main.bounds)
}

@Test @MainActor func filmstripClicksPromoteOnceWithoutSendingPointerEventsToTheGuest() throws {
    let (window, grid, cards) = try filmstripFixture(count: 3)
    defer { window.orderOut(nil) }
    let card = cards[1]
    let video = try #require(card.video)
    let bitmap = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    video.presentRDP(try #require(bitmap.makeImage()), revision: 1)
    var guestEvents = 0
    video.onPointer = { _ in guestEvents += 1 }
    var selected = 0
    card.onSelectThumbnail = {
        selected += 1
        grid.show([card, cards[0], cards[2]], mode: .hero)
        grid.layoutSubtreeIfNeeded()
    }
    defer { card.onSelectThumbnail = nil }
    for onHeader in [false, true] {
        grid.show(cards, mode: .hero)
        grid.layoutSubtreeIfNeeded()
        let point = onHeader ? NSPoint(x: 30, y: 14) : NSPoint(x: video.frame.midX, y: video.frame.midY)
        let hit = try #require(card.hitTest(card.convert(point, to: card.superview)))
        let location = card.convert(point, to: nil)
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        #expect(hit === card)
        #expect(hit.acceptsFirstMouse(for: click))
        hit.mouseDown(with: click)
        let release = try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: location, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 1))
        hit.mouseUp(with: release)
        #expect(!card.isThumbnail && card.superview === grid.documentView)
        let center = NSPoint(x: video.frame.midX, y: video.frame.midY)
        #expect(card.hitTest(card.convert(center, to: card.superview)) === video)
    }
    #expect(selected == 2)
    #expect(guestEvents == 0)
}

@Test @MainActor func filmstripShowsFailureActionsOnlyWhenTheCardCanReceiveThem() throws {
    let (window, grid, cards) = try filmstripFixture(count: 2)
    defer { window.orderOut(nil) }
    let failing = cards[1]
    failing.showEnded(.failed("Host unreachable"))
    grid.layoutSubtreeIfNeeded()
    #expect(failing.doctorButton.isHidden)
    grid.show([failing, cards[0]], mode: .hero)
    grid.layoutSubtreeIfNeeded()
    #expect(!failing.doctorButton.isHidden)
    grid.show(cards, mode: .hero)
    grid.layoutSubtreeIfNeeded()
    #expect(failing.doctorButton.isHidden)
}
#endif
