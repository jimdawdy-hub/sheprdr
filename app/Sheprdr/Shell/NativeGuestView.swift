#if canImport(CSheprdrRDP)
import AppKit
import AVFoundation

@MainActor
final class NativeGuestView: NSView {
    var image: CGImage? {
        didSet {
            if image == nil { lastPixel = nil }
            needsDisplay = true
        }
    }
    var onPointer: ((GuestPointerEvent) -> Void)?
    private var tracking: NSTrackingArea?
    private var lastPixel: GuestPixel?
    private var streamSize: (width: Int, height: Int)?
    private lazy var streamLayer: AVSampleBufferDisplayLayer = {
        let video = AVSampleBufferDisplayLayer()
        video.videoGravity = .resizeAspect
        return video
    }()

    var hasFrame: Bool {
        if image != nil { return true }
        guard streamSize != nil else { return false }
        if #available(macOS 14.4, *) { return streamLayer.sampleBufferRenderer.displayedPixelBuffer() != nil }
        return streamLayer.sampleBufferRenderer.status == .rendering
    }
    var streamCanAcceptFrames: Bool { streamLayer.sampleBufferRenderer.isReadyForMoreMediaData }
    var streamNeedsReset: Bool { streamLayer.sampleBufferRenderer.requiresFlushToResumeDecoding }

    override var isFlipped: Bool { true }

    private var fitted: DesktopFittedImage? {
        if let image { return DesktopFittedImage(view: bounds, pixelWidth: image.width, pixelHeight: image.height) }
        guard let streamSize else { return nil }
        return DesktopFittedImage(view: bounds, pixelWidth: streamSize.width, pixelHeight: streamSize.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        (image == nil && streamSize == nil ? NSColor.controlBackgroundColor : NSColor.black).setFill()
        // AppKit may invalidate pixels outside this tile.
        NSBezierPath(rect: bounds).fill()
        guard let image, let fitted else { return }
        NSImage(cgImage: image, size: fitted.rect.size)
            .draw(in: fitted.rect, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self
        )
        tracking = area
        addTrackingArea(area)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        if streamSize != nil { streamLayer.frame = bounds }
    }

    func presentStream(_ buffer: CMSampleBuffer, width: Int, height: Int) {
        if streamSize == nil {
            wantsLayer = true
            layer?.addSublayer(streamLayer)
            streamLayer.frame = bounds
        }
        streamSize = (width, height)
        streamLayer.sampleBufferRenderer.enqueue(buffer)
        needsDisplay = true
    }

    func resetStream() {
        streamLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    }

    func clearFrame() {
        if image != nil { image = nil }
        if streamSize != nil {
            resetStream()
            streamLayer.removeFromSuperlayer()
            streamSize = nil
            lastPixel = nil
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) { button(.left, down: true, event: event) }
    override func mouseUp(with event: NSEvent) { button(.left, down: false, event: event) }
    override func rightMouseDown(with event: NSEvent) { button(.right, down: true, event: event) }
    override func rightMouseUp(with event: NSEvent) { button(.right, down: false, event: event) }

    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 { button(.middle, down: true, event: event) }
    }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { button(.middle, down: false, event: event) }
    }

    override func mouseMoved(with event: NSEvent) { move(event) }
    override func mouseDragged(with event: NSEvent) { move(event) }
    override func rightMouseDragged(with event: NSEvent) { move(event) }
    override func otherMouseDragged(with event: NSEvent) { move(event) }

    override func scrollWheel(with event: NSEvent) {
        guard let pixel = location(event) else { return }
        onPointer?(.wheel(vertical: scrollUnits(event.scrollingDeltaY),
                          horizontal: scrollUnits(event.scrollingDeltaX), at: pixel))
    }

    private func location(_ event: NSEvent) -> GuestPixel? {
        fitted?.pixel(at: convert(event.locationInWindow, from: nil), flipped: isFlipped)
    }

    private func move(_ event: NSEvent) {
        guard let pixel = location(event) else { return }
        lastPixel = pixel
        onPointer?(.move(pixel))
    }

    private func button(_ button: GuestButton, down: Bool, event: NSEvent) {
        guard let pixel = location(event) ?? (down ? nil : lastPixel) else { return }
        lastPixel = pixel
        onPointer?(.button(button, down: down, at: pixel))
    }

    private func scrollUnits(_ delta: CGFloat) -> Int {
        guard delta.isFinite, delta != 0 else { return 0 }
        let units = max(1, Int(min(120, abs(delta) * 12)))
        return delta < 0 ? -units : units
    }
}
#endif
