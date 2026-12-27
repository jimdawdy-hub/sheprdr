#if canImport(CSheprdrMoonlight)
import CoreGraphics
import Foundation
import Testing
@testable import SheprdrCompanion

@MainActor struct MoonlightScreenshotTests {
    private func syntheticKeyframe() throws -> H264AccessUnit {
        // Synthetic solid red 64×32 baseline H.264 access unit.
        return try H264AccessUnit(annexB: Data([
            0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0xc0, 0x0a, 0xda, 0x11, 0x6c, 0x04,
            0x40, 0x00, 0x00, 0x03, 0x00, 0x40, 0x00, 0x00, 0x0c, 0x83, 0xc4, 0x89,
            0xa8, 0x00, 0x00, 0x00, 0x01, 0x68, 0xce, 0x0f, 0xc8, 0x00, 0x00, 0x01,
            0x65, 0x88, 0x84, 0x3a, 0x11, 0x8a, 0x00, 0x02, 0x18, 0xf1, 0xc0, 0x00,
            0x40, 0xf6, 0x38, 0x00, 0x08, 0x79, 0x49, 0xc9, 0xc9, 0xd7, 0x5d, 0x75, 0xe0
        ]))
    }

    @Test func captureDecodesOnlyTheRequestedKeyframeAndLeavesTheStreamAvailable() async throws {
        let keyframe = try syntheticKeyframe()
        let stream = MoonlightPresentation()
        let interframe = try H264AccessUnit(annexB: Data([0, 0, 1, 0x41, 1]))
        try #require(stream.sample(keyframe) != nil)
        var requested = 0
        let result = await stream.captureNextFrame {
            requested += 1
            #expect(stream.sample(interframe) != nil)
            #expect(stream.sample(keyframe) != nil)
        }
        #expect(requested == 1)
        let image = try #require(result)
        #expect(image.width == 64 && image.height == 32)
        let stale = await stream.captureNextFrame(timeout: .milliseconds(50)) {
            #expect(stream.sample(interframe) != nil)
        }
        #expect(stale == nil)
    }

    @Test func cancelledOrResetScreenshotsDoNotReceiveTheNextSessionsFrame() async throws {
        let stream = MoonlightPresentation()
        let frame = try syntheticKeyframe()
        let cancelled = await stream.captureNextFrame {
            stream.cancelCapture()
            _ = stream.sample(frame)
        }
        #expect(cancelled == nil)
        var requested = 0
        let pending = Task { await stream.captureNextFrame { requested += 1 } }
        for _ in 0..<100 where requested == 0 { try await Task.sleep(for: .milliseconds(10)) }
        try #require(requested == 1)
        let second = await stream.captureNextFrame { requested += 1 }
        #expect(second == nil && requested == 1)
        pending.cancel()
        #expect(await pending.value == nil)
        let next = await stream.captureNextFrame { _ = stream.sample(frame) }
        #expect(next?.width == 64)
    }
}
#endif
