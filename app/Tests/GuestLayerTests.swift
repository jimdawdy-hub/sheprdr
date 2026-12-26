#if canImport(CSheprdrRDP)
import AppKit
import AVFoundation
import Testing
@testable import SheprdrCompanion

@MainActor struct GuestLayerTests {
    private func image(width: Int = 80, height: Int = 40) throws -> CGImage {
        let bitmap = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        return try #require(bitmap.makeImage())
    }

    @Test func layerPresentsOnlyNewRDPRevisionsAndResetsWhenDisconnected() throws {
        _ = NSApplication.shared
        let size = NSRect(x: 0, y: 0, width: 240, height: 180)
        let view = NativeGuestView(frame: size)
        let first = try image()
        let second = try image(width: 100)
        view.presentRDP(first, revision: 7)
        let layers = try #require(view.layer?.sublayers)
        let video = try #require(layers.first { $0.contents as AnyObject? === first })
        #expect(video.contentsGravity == .resizeAspect)
        #expect(video.frame == view.bounds)
        #expect(video.magnificationFilter == .nearest)
        view.presentRDP(second, revision: 7)
        view.presentRDP(second, revision: 6)
        #expect(video.contents as AnyObject? === first)
        view.presentRDP(second, revision: 9)
        #expect(video.contents as AnyObject? === second)
        #expect(video.animationKeys()?.isEmpty != false)
        view.setFrameSize(NSSize(width: 320, height: 120))
        view.layoutSubtreeIfNeeded()
        #expect(video.frame == view.bounds)
        view.clearFrame()
        #expect(!view.hasFrame && video.contents == nil)
        view.presentRDP(first, revision: 1)
        #expect(video.contents as AnyObject? === first)
    }

    private func sample(level: UInt8, width: Int = 128, height: Int = 64, planar: Bool = false) throws -> CMSampleBuffer {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        let type = planar ? kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange : kCVPixelFormatType_32BGRA
        try #require(CVPixelBufferCreate(nil, width, height, type, attributes, &buffer) == kCVReturnSuccess)
        let pixels = try #require(buffer)
        try #require(CVPixelBufferLockBaseAddress(pixels, []) == kCVReturnSuccess)
        if planar {
            for plane in 0...1 {
                let base = try #require(CVPixelBufferGetBaseAddressOfPlane(pixels, plane))
                let bytes = CVPixelBufferGetBytesPerRowOfPlane(pixels, plane) * CVPixelBufferGetHeightOfPlane(pixels, plane)
                memset(base, plane == 0 ? Int32(level) : 128, bytes)
            }
        } else {
            let base = try #require(CVPixelBufferGetBaseAddress(pixels))
            memset(base, Int32(level), CVPixelBufferGetBytesPerRow(pixels) * height)
        }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        var format: CMVideoFormatDescription?
        try #require(CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixels,
            formatDescriptionOut: &format) == noErr)
        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: .invalid,
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        let description = try #require(format)
        try #require(CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixels,
            formatDescription: description, sampleTiming: &timing, sampleBufferOut: &sample) == noErr)
        return try #require(sample)
    }

    @Test func nativeScreenshotKeepsOriginalResolutionAndClearsOnDisconnect() async throws {
        _ = NSApplication.shared
        let rect = NSRect(x: 0, y: 0, width: 48, height: 36)
        let view = NativeGuestView(frame: rect)
        #expect(view.nativeScreenshot() == nil)
        let desktop = try image()
        view.presentRDP(desktop, revision: 2)
        #expect(view.nativeScreenshot() === desktop)
        view.clearFrame()
        #expect(view.nativeScreenshot() == nil)

        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFrontRegardless()
        defer { window.close() }
        view.presentStream(try sample(level: 255), width: 128, height: 64, sequence: 1)
        for _ in 0..<100 where !view.hasFrame { try await Task.sleep(for: .milliseconds(20)) }
        guard #available(macOS 14.4, *) else {
            #expect(view.nativeScreenshot() == nil)
            return
        }
        let screenshot = try #require(view.nativeScreenshot())
        #expect(screenshot.width == 128 && screenshot.height == 64)
        view.clearFrame()
        #expect(view.nativeScreenshot() == nil)
    }

    @Test func moonlightVisualActivityIgnoresRepeatedImagesAndPausesWhileHidden() async throws {
        guard #available(macOS 14.4, *) else { return }
        _ = NSApplication.shared
        let rect = NSRect(x: 96, y: 96, width: 256, height: 128)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.orderFrontRegardless()
        defer { window.close() }
        for planar in [true, false] {
            let view = NativeGuestView(frame: rect)
            window.contentView = view
            #expect(view.visualFingerprint() == nil)
            view.presentStream(try sample(level: 240, planar: planar), width: 128, height: 64, sequence: 1)
            for _ in 0..<100 where !view.hasFrame || !view.isVisibleForPresentation {
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(view.hasFrame && view.isVisibleForPresentation)
            let first = try #require(view.visualFingerprint())
            view.presentStream(try sample(level: 240, planar: planar), width: 128, height: 64, sequence: 2)
            try await Task.sleep(for: .milliseconds(60))
            #expect(view.visualFingerprint() == first)
            view.presentStream(try sample(level: 24, planar: planar), width: 128, height: 64, sequence: 3)
            for _ in 0..<100 where view.visualFingerprint() == first {
                try await Task.sleep(for: .milliseconds(20))
            }
            let changed = try #require(view.visualFingerprint())
            #expect(changed != first)
            view.isHidden = true
            #expect(view.visualFingerprint() == nil)
            view.isHidden = false
            view.clearFrame()
            #expect(view.visualFingerprint() == nil)
        }
    }
}
#endif
