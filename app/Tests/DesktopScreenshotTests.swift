#if canImport(CSheprdrRDP)
import AppKit
import ImageIO
import Testing
@testable import SheprdrCompanion

@MainActor struct DesktopScreenshotTests {
    @MainActor private class Session: NativeDesktopSession {
        var target: DesktopInputTarget
        var status = NativeDesktopStatus.ready
        var frame: CGImage?
        init(_ transport: DesktopInputTarget.Transport = .rdp) {
            target = .init(id: "synthetic", generation: 9, transport: transport)
        }
        func present(in view: NativeGuestView) {}
        func paste(_ text: GuestPasteText, terminal: Bool) async throws {}
        func key(_ code: UInt16, down: Bool, repeated: Bool) {}
        func pointer(_ event: GuestPointerEvent) {}
        func synchronizeKeys(capsLock: Bool) {}
        func disconnect() { status = .disconnected }
    }

    private final class RDP: Session, DesktopScreenshot.Framebuffer {
        func nativeScreenshot() -> CGImage? { frame }
    }

    private final class Stream: Session, DesktopScreenshot.Keyframe {
        var requests = 0
        var duringCapture: (() -> Void)?
        init() { super.init(.moonlight) }
        func captureNextFrame() async -> CGImage? {
            requests += 1
            await Task.yield()
            duringCapture?()
            return frame
        }
    }

    private func image(_ width: Int, _ height: Int) throws -> CGImage {
        let bitmap = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        bitmap.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(bitmap.makeImage())
    }

    private func guestView() -> NativeGuestView {
        _ = NSApplication.shared
        return NativeGuestView(frame: CGRect(x: 0, y: 0, width: 48, height: 36))
    }

    private func expectPNG(_ board: NSPasteboard, _ width: Int, _ height: Int) throws {
        #expect(board.pasteboardItems?.first?.types == [.png])
        let data = try #require(board.data(forType: .png))
        #expect(data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(decoded.width == width && decoded.height == height)
        let pixel = try #require(NSBitmapImageRep(cgImage: decoded).colorAt(x: 0, y: 0))
        #expect(pixel.redComponent == 1 && pixel.greenComponent == 0 && pixel.blueComponent == 0)
    }

    @Test func prefersFreshRDPFramebufferAndNeverPublishesAnOldViewForAnEmptyFramebuffer() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let view = guestView()
        view.presentRDP(try image(128, 64), revision: 1)
        let session = RDP()
        session.frame = try image(256, 144)
        let copied = await DesktopScreenshot.copy(session, from: view, to: board) { true }
        #expect(copied)
        try expectPNG(board, 256, 144)
        session.frame = nil
        let before = board.changeCount
        let absent = await DesktopScreenshot.copy(session, from: view, to: board) { true }
        #expect(!absent && board.changeCount == before)
    }

    @Test func usesFullResolutionViewPixelsBeforeRequestingANewVideoFrame() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let view = guestView()
        view.presentRDP(try image(121, 73), revision: 1)
        let stream = Stream()
        stream.frame = try image(192, 108)
        let shown = await DesktopScreenshot.copy(stream, from: view, to: board) { true }
        #expect(shown && stream.requests == 0)
        try expectPNG(board, 121, 73)
        view.clearFrame()
        let captured = await DesktopScreenshot.copy(stream, from: view, to: board) { true }
        #expect(captured && stream.requests == 1)
        try expectPNG(board, 192, 108)
    }

    @Test func missingOversizedStaleAndCancelledFramesLeaveTheClipboardIntact() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        try #require(board.setString("keep", forType: .string))
        let before = board.changeCount
        let view = guestView()
        let stream = Stream()
        let missing = await DesktopScreenshot.copy(stream, from: view, to: board) { true }
        #expect(!missing && stream.requests == 1)
        stream.frame = try image(96, 64)
        let stale = await DesktopScreenshot.copy(stream, from: view, to: board) { false }
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await DesktopScreenshot.copy(stream, from: view, to: board) { true }
        }.value
        stream.disconnect()
        let offline = await DesktopScreenshot.copy(stream, from: view, to: board) { true }
        #expect(!stale && !cancelled && !offline && stream.requests == 1)
        view.presentRDP(try image(8193, 4), revision: 1)
        let oversized = await DesktopScreenshot.copy(Session(), from: view, to: board) { true }
        #expect(!oversized && board.changeCount == before)
        #expect(board.string(forType: .string) == "keep")
    }

    @Test func dropsCapturesThatLoseTheirTargetOrReadinessWhileAwaitingAKeyframe() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let view = guestView()
        let before = board.changeCount
        let stream = Stream()
        stream.frame = try image(128, 96)
        var current = true
        stream.duringCapture = { current = false }
        let stale = await DesktopScreenshot.copy(stream, from: view, to: board) { current }
        stream.duringCapture = { [weak stream] in
            stream?.target = .init(id: "synthetic", generation: 10, transport: .moonlight)
        }
        let replaced = await DesktopScreenshot.copy(stream, from: view, to: board) { true }
        stream.duringCapture = { withUnsafeCurrentTask { $0?.cancel() } }
        let cancelled = await Task { await DesktopScreenshot.copy(stream, from: view, to: board) { true } }.value
        stream.duringCapture = { [weak stream] in stream?.disconnect() }
        let offline = await DesktopScreenshot.copy(stream, from: view, to: board) { true }
        #expect(stream.requests == 4)
        #expect(!stale && !replaced && !cancelled && !offline)
        #expect(board.changeCount == before)
    }

    @Test func readsTheSourcePixelsForEncodingOffTheMainThread() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        // This lazy provider yields black pixels on the main thread and white elsewhere.
        var callbacks = CGDataProviderDirectCallbacks(version: 0, getBytePointer: nil, releaseBytePointer: nil,
            getBytesAtPosition: { _, dest, _, count in
                memset(dest, Thread.isMainThread ? 0 : 255, count)
                return count
            }, releaseInfo: nil)
        let provider = try #require(CGDataProvider(directInfo: nil, size: 128 * 64 * 4, callbacks: &callbacks))
        let session = RDP()
        session.frame = try #require(CGImage(width: 128, height: 64, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: 128 * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let copied = await DesktopScreenshot.copy(session, from: guestView(), to: board) { true }
        try #require(copied)
        let data = try #require(board.data(forType: .png))
        let color = try #require(NSBitmapImageRep(data: data)?.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB))
        #expect(color.redComponent > 0.9)
    }

    @Test func aNewerMacClipboardChangeWinsOverAnInFlightCapture() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let stream = Stream()
        stream.frame = try image(96, 64)
        stream.duringCapture = {
            board.clearContents()
            #expect(board.setString("newer", forType: .string))
        }
        let copied = await DesktopScreenshot.copy(stream, from: guestView(), to: board) { true }
        #expect(!copied && board.string(forType: .string) == "newer")
    }
}
#endif
