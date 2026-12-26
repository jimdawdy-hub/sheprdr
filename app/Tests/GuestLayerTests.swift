#if canImport(CSheprdrRDP)
import AppKit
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
}
#endif
