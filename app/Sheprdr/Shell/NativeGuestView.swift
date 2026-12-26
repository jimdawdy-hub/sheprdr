#if canImport(CSheprdrRDP)
import AppKit
import AVFoundation
import VideoToolbox

@MainActor
final class NativeGuestView: NSView {
    var onPointer: ((GuestPointerEvent) -> Void)?
    private var rdpFrame: CGImage?
    private lazy var rdpLayer: CALayer = {
        let video = CALayer()
        video.contentsGravity = .resizeAspect
        video.magnificationFilter = .nearest
        video.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        return video
    }()
    private var rdpStatistics = RDPDrawStatistics()
    private var moonlightStatistics = MoonlightInputStatistics()
    private var rendererEpoch: UInt64 = 0
    private var tracking: NSTrackingArea?
    private var lastPixel: GuestPixel?
    private var streamSize: (width: Int, height: Int)?
    private lazy var streamLayer: AVSampleBufferDisplayLayer = {
        let video = AVSampleBufferDisplayLayer()
        video.videoGravity = .resizeAspect
        return video
    }()

    var isVisibleForPresentation: Bool {
        guard let window, window.isVisible, !window.isMiniaturized else { return false }
        return window.occlusionState.contains(.visible) && !isHiddenOrHasHiddenAncestor &&
            !visibleRect.intersection(bounds).isEmpty
    }

    var hasFrame: Bool {
        if rdpFrame != nil { return true }
        guard streamSize != nil else { return false }
        if #available(macOS 14.4, *) { return streamLayer.sampleBufferRenderer.displayedPixelBuffer() != nil }
        return streamLayer.sampleBufferRenderer.status == .rendering
    }
    var streamCanAcceptFrames: Bool { streamLayer.sampleBufferRenderer.isReadyForMoreMediaData }
    var streamNeedsReset: Bool { streamLayer.sampleBufferRenderer.requiresFlushToResumeDecoding }

    func nativeScreenshot() -> CGImage? {
        if let rdpFrame { return rdpFrame }
        guard #available(macOS 14.4, *), streamSize != nil,
              let pixels = streamLayer.sampleBufferRenderer.displayedPixelBuffer() else { return nil }
        var image: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &image) == noErr else { return nil }
        return image
    }

    override var isFlipped: Bool { true }

    private var fitted: DesktopFittedImage? {
        if let image = rdpFrame {
            return DesktopFittedImage(view: bounds, pixelWidth: image.width, pixelHeight: image.height)
        }
        guard let streamSize else { return nil }
        return DesktopFittedImage(view: bounds, pixelWidth: streamSize.width, pixelHeight: streamSize.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        (rdpFrame == nil && streamSize == nil ? NSColor.controlBackgroundColor : NSColor.black).setFill()
        // AppKit may invalidate pixels outside this tile.
        NSBezierPath(rect: bounds).fill()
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
        if rdpFrame != nil { rdpLayer.frame = bounds }
        if streamSize != nil { streamLayer.frame = bounds }
    }

    func presentRDP(_ image: CGImage, revision: UInt64) {
        guard revision > rdpStatistics.latestRevision else { return }
        if rdpFrame == nil {
            wantsLayer = true
            layer?.addSublayer(rdpLayer)
            rdpLayer.frame = bounds
            needsDisplay = true
        }
        rdpFrame = image
        rdpLayer.contents = image
        rdpStatistics.recordDraw(revision: revision)
    }

    func presentStream(_ buffer: CMSampleBuffer, width: Int, height: Int, sequence: UInt32) {
        if streamSize == nil {
            wantsLayer = true
            layer?.addSublayer(streamLayer)
            streamLayer.frame = bounds
        }
        streamSize = (width, height)
        streamLayer.sampleBufferRenderer.enqueue(buffer)
        moonlightStatistics.recordSubmission(sequence: sequence)
        needsDisplay = true
    }

    func resetStream() {
        rendererEpoch += 1
        streamLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    }

    func clearFrame() {
        if rdpFrame != nil {
            rdpLayer.contents = nil
            rdpLayer.removeFromSuperlayer()
            rdpFrame = nil
            rdpStatistics = RDPDrawStatistics()
            lastPixel = nil
            needsDisplay = true
        }
        if streamSize != nil {
            resetStream()
            streamLayer.removeFromSuperlayer()
            streamSize = nil
            moonlightStatistics = MoonlightInputStatistics()
            lastPixel = nil
            needsDisplay = true
        }
    }

    func frameSample(for target: DesktopInputTarget) async -> NativeFrameSample? {
        guard let window, isVisibleForPresentation else { return nil }
        switch target.transport {
        case .rdp:
            guard let image = rdpFrame, rdpStatistics.drawn > 0 else { return nil }
            return NativeFrameSample(tile: target.id, generation: target.generation, width: image.width,
                                     height: image.height, rdp: rdpStatistics)
        case .moonlight:
            guard let streamSize, hasFrame else { return nil }
            let epoch = rendererEpoch
            var renderStatistics: MoonlightRenderStatistics?
            if #available(macOS 14.4, *), let metrics = await streamLayer.sampleBufferRenderer.videoPerformanceMetrics {
                renderStatistics = MoonlightRenderStatistics(frames: metrics.totalNumberOfFrames,
                                                            dropped: metrics.numberOfDroppedFrames)
            }
            guard rendererEpoch == epoch, self.window === window, isVisibleForPresentation else { return nil }
            return NativeFrameSample(tile: target.id, generation: target.generation, width: streamSize.width,
                                     height: streamSize.height, moonlight: moonlightStatistics, rendererEpoch: epoch,
                                     renderer: renderStatistics)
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
