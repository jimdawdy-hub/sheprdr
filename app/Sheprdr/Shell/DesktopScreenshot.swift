#if canImport(CSheprdrRDP)
import AppKit
import ImageIO
import UniformTypeIdentifiers

@MainActor
enum DesktopScreenshot {
    @MainActor protocol Framebuffer: NativeDesktopSession { func nativeScreenshot() -> CGImage? }
    @MainActor protocol Keyframe: NativeDesktopSession { func captureNextFrame() async -> CGImage? }

    static func copy(_ session: any NativeDesktopSession, from view: NativeGuestView,
                     to pasteboard: NSPasteboard, isCurrent: @MainActor () -> Bool) async -> Bool {
        let target = session.target
        let change = pasteboard.changeCount
        func canPublish() -> Bool {
            isCurrent() && session.target == target && session.status == .ready &&
                !Task.isCancelled && pasteboard.changeCount == change
        }
        guard canPublish() else { return false }

        let image: CGImage?
        if let framebuffer = session as? any Framebuffer {
            // A throttled or recently resized RDP view can still contain an older frame.
            image = framebuffer.nativeScreenshot()
        } else if let displayed = view.nativeScreenshot() {
            image = displayed
        } else {
            image = await (session as? any Keyframe)?.captureNextFrame()
        }
        guard let image, canPublish(), let png = await encode(image) else { return false }
        let item = NSPasteboardItem()
        guard item.setData(png, forType: .png), canPublish() else { return false }
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }

    // Keep ImageIO off the main actor and inherit the caller's cancellation.
    private nonisolated static func encode(_ image: CGImage) async -> Data? {
        let maxEdge = 8192 // Native transports bound frames to 8192² pixels at four bytes per pixel.
        guard !Task.isCancelled, (1...maxEdge).contains(image.width), (1...maxEdge).contains(image.height),
              image.bytesPerRow <= maxEdge * maxEdge * 4 / image.height else { return nil }
        return autoreleasepool {
            let bytes = NSMutableData()
            let type = UTType.png.identifier as CFString
            guard let destination = CGImageDestinationCreateWithData(bytes, type, 1, nil) else { return nil }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination), !Task.isCancelled else { return nil }
            return bytes as Data
        }
    }
}

extension RDPDesktopSession: DesktopScreenshot.Framebuffer {}
#if canImport(CSheprdrMoonlight)
extension MoonlightDesktopSession: DesktopScreenshot.Keyframe {}
#endif
#endif
