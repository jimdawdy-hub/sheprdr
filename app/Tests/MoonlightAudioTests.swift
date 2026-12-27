#if canImport(CSheprdrMoonlight)
import AVFAudio
import CSheprdrMoonlight
import Testing
@testable import SheprdrCompanion

@Test @MainActor func moonlightAudioRoutesOnlyVisibleOptedInPCM() throws {
    let engine = AVAudioEngine()
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
    try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 256)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 256))
    var sink: SheprdrMoonlightAudio?
    var context: UnsafeMutableRawPointer?
    var activations = 0
    let route = MoonlightAudio(player: DesktopAudio(engine: engine)) { callback, owner in
        sink = callback
        context = owner
        if callback != nil { activations += 1 }
    }
    defer { withExtendedLifetime(route) {} }
    #expect(!engine.isRunning && activations == 0)
    route.enabled = true
    route.enabled = true
    #expect(activations == 1)
    let callback = try #require(sink)
    let owner = try #require(context)
    func feed() {
        [Int16(16_384), -8_192].withUnsafeBufferPointer { samples in
            callback(owner, samples.baseAddress, samples.count)
        }
    }
    feed()
    try #require(engine.isRunning)
    try #require(try engine.renderOffline(1, to: buffer) == .success)
    let output = try #require(buffer.floatChannelData)
    #expect(output[0][0] == 0.5 && output[1][0] == -0.25)
    route.paused = true
    #expect(sink == nil && context == nil)
    feed() // A callback already copied by the reader cannot restart hidden audio.
    #expect(!engine.isRunning)
    route.paused = false
    #expect(activations == 2)
    feed()
    #expect(engine.isRunning)
    route.enabled = false
    route.paused = true
    route.paused = false
    feed()
    #expect(!engine.isRunning && activations == 2)
}
#endif
