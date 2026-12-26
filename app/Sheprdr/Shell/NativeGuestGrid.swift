#if canImport(CSheprdrRDP)
import AppKit

/// Scroll only when a guest would otherwise be too short to use.
final class NativeGuestGrid: NSScrollView {
    private final class Canvas: NSView { override var isFlipped: Bool { true } }
    private let canvas = Canvas()
    private var guests: [NSView] = []
    private var mode: GuestGridLayout.Mode = .grid

    init() {
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        documentView = canvas
    }

    required init?(coder: NSCoder) { return nil }

    func show(_ views: [NSView], mode: GuestGridLayout.Mode) {
        self.mode = mode
        for view in guests where !views.contains(view) { view.removeFromSuperview() }
        for view in views where view.superview !== canvas { canvas.addSubview(view) }
        guests = views
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let size = contentView.bounds.size
        let frames = GuestGridLayout.frames(count: guests.count, available: size, mode: mode)
        let extent = NSSize(width: size.width, height: max(size.height, frames.last?.maxY ?? 0))
        if canvas.frame.size != extent { canvas.setFrameSize(extent) }
        for (view, frame) in zip(guests, frames) where view.frame != frame { view.frame = frame }
    }
}
#endif
