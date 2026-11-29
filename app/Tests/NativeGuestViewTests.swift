#if canImport(CSheprdrRDP)
import AppKit
import Testing

@testable import SheprdrCompanion

@Test @MainActor func guestDrawingStaysInsideTheTileWhenTheDirtyRectIsLarger() throws {
    let view = NativeGuestView(frame: NSRect(x: 0, y: 0, width: 24, height: 64))
    let canvas = NSRect(x: 0, y: 0, width: 64, height: 64)
    let bitmap = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ))
    let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    context.cgContext.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    context.cgContext.fill(canvas)

    view.draw(canvas)

    let inside = try #require(bitmap.colorAt(x: 8, y: 32)?.usingColorSpace(NSColorSpace.deviceRGB))
    let outside = try #require(bitmap.colorAt(x: 48, y: 32)?.usingColorSpace(NSColorSpace.deviceRGB))
    #expect(inside.redComponent < 0.9 || inside.greenComponent > 0.1)
    #expect(outside.redComponent > 0.9 && outside.greenComponent < 0.1 && outside.blueComponent < 0.1)
}
#endif
