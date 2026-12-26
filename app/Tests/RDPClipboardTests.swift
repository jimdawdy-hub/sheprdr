#if canImport(CSheprdrRDP)
import AppKit
import Testing
@testable import SheprdrCompanion

@MainActor @Suite(.serialized)
struct RDPClipboardTests {
    // Two padded 24-bit BGR rows. The top row is red, green. The bottom is blue, white.
    private let dib = Data([
        40,0,0,0, 2,0,0,0, 2,0,0,0, 1,0,24,0, 0,0,0,0, 16,0,0,0,
        0,0,0,0, 0,0,0,0, 0,0,0,0, 0,0,0,0,
        255,0,0, 255,255,255, 0,0, 0,0,255, 0,255,0, 0,0
    ])

    @Test func bitmapPreservesRowsAndColorsAcrossPNGAndTIFF() throws {
        let image = try RDPClipboardImage(dib: dib)
        let fromPNG = try RDPClipboardImage(png: image.png)
        let fromTIFF = try RDPClipboardImage(tiff: #require(image.tiff))
        let color = try #require(NSBitmapImageRep(data: image.png)?.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB))
        #expect(color.redComponent > 0.95 && color.blueComponent < 0.05)
        for decoded in [image, fromPNG, fromTIFF] {
            #expect(decoded.dib.count == 56)
            #expect(decoded.dib[14] == 32)
            #expect(decoded.dib[40...42] == Data([255, 0, 0]))
            #expect(decoded.dib[48...50] == Data([0, 0, 255]))
        }
        var topDown = dib
        topDown.replaceSubrange(8..<12, with: [254, 255, 255, 255])
        topDown.replaceSubrange(40..<56, with: dib.suffix(8) + dib[40..<48])
        #expect(try RDPClipboardImage(dib: topDown).dib == image.dib)
        #expect(try RDPClipboardImage(dib: image.dib).dib == image.dib)
        for offset in [0, 4, 8, 12, 14, 16, 20, 32] {
            var invalid = dib
            invalid.replaceSubrange(offset..<(offset + 4), with: [0, 0, 0, 128])
            #expect(throws: RDPClipboardError.invalidImage) { try RDPClipboardImage(dib: invalid) }
        }
        #expect(throws: RDPClipboardError.invalidImage) { try RDPClipboardImage(dib: dib.dropLast()) }
        #expect(throws: RDPClipboardError.invalidImage) { try RDPClipboardImage(png: dib) }
        #expect(throws: RDPClipboardError.invalidImage) { try RDPClipboardImage(tiff: image.png) }
    }

    @Test func cliphubUsesOnlySunshinePeersEvenInSharedMode() throws {
        let source = WorkspaceSettingsStore.starter + """

        [[tiles]]
        id = "one"
        label = "RDP desktop"
        kind = "rdp"
        host = "one.test"
        port = 3389
        width = 1280
        height = 800
        ssh_target = "rdp-peer"

        [[tiles]]
        id = "two"
        label = "Sunshine desktop"
        kind = "moonlight"
        host = "two.test"
        app = "Desktop"
        codec = "h264"
        width = 1280
        height = 800
        fps = 30
        ssh_target = "sunshine-peer"
        """
        for mode in ["focused", "shared"] {
            let config = try WorkspaceConfig.load(Data(source.replacingOccurrences(of: "focused", with: mode).utf8))
            let rdp = config.tiles.filter { $0.kind == .rdp }
            #expect(NativeClipboardController(config: config, profiles: rdp) { _ in } == nil)
            let controller = try #require(NativeClipboardController(config: config, profiles: config.tiles) { _ in })
            #expect(controller.arguments.contains { $0.contains("sunshine-peer") })
            #expect(!controller.arguments.contains { $0.contains("rdp-peer") })
        }
    }
}
#endif
