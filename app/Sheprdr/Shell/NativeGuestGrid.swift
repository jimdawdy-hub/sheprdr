#if canImport(CSheprdrRDP)
import AppKit

final class NativeGuestGrid: NSScrollView {
    private final class Canvas: NSView { override var isFlipped: Bool { true } }
    private let canvas = Canvas()
    private let strip = NSScrollView()
    private let thumbnails = Canvas()
    private var guests: [NSView] = []
    private var mode: GuestGridLayout.Mode = .grid

    init() {
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        documentView = canvas
        strip.drawsBackground = false
        strip.hasHorizontalScroller = true
        strip.autohidesScrollers = true
        strip.scrollerStyle = .overlay
        strip.verticalScrollElasticity = .none
        strip.documentView = thumbnails
    }

    required init?(coder: NSCoder) { return nil }

    func show(_ views: [NSView], mode: GuestGridLayout.Mode) {
        if self.mode != mode { contentView.scroll(to: .zero) }
        self.mode = mode
        for view in guests where !views.contains(view) {
            (view as? NativeTileCard)?.isThumbnail = false
            view.removeFromSuperview()
        }
        if mode == .hero && views.count > 1 {
            if strip.superview == nil { canvas.addSubview(strip) }
        } else if strip.superview != nil {
            strip.contentView.scroll(to: .zero)
            strip.removeFromSuperview()
        }
        for (index, view) in views.enumerated() {
            let thumbnail = mode == .hero && index > 0
            (view as? NativeTileCard)?.isThumbnail = thumbnail
            let destination = thumbnail ? thumbnails : canvas
            if view.superview !== destination { destination.addSubview(view) }
        }
        guests = views
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let size = contentView.bounds.size
        let frames = GuestGridLayout.frames(count: guests.count, available: size, mode: mode)
        let extent = NSSize(width: size.width, height: max(size.height, frames.last?.maxY ?? 0))
        if canvas.frame.size != extent { canvas.setFrameSize(extent) }
        if mode == .hero, frames.count > 1, let last = frames.last {
            let viewport = NSRect(x: 0, y: last.minY, width: size.width, height: last.height)
            if strip.frame != viewport { strip.frame = viewport }
            let rowSize = NSSize(width: max(size.width, last.maxX), height: strip.contentSize.height)
            if thumbnails.frame.size != rowSize { thumbnails.setFrameSize(rowSize) }
        }
        var movedFocus: NativeTileCard?
        for (view, frame) in zip(guests, frames) {
            var local = frame
            if view.superview === thumbnails {
                local.origin.y = 0
                local.size.height = thumbnails.bounds.height
            }
            guard view.frame != local else { continue }
            view.frame = local
            if mode == .grid, let card = view as? NativeTileCard, card.selected { movedFocus = card }
        }
        if let movedFocus { movedFocus.scrollToVisible(movedFocus.bounds) }
    }
}
#endif
