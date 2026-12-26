#if canImport(CSheprdrRDP)
import AVFAudio
import Testing
@testable import SheprdrCompanion

@Test func desktopAudioStaysSilentUntilEnabledThenPlaysStereoAndFlushesOnMute() throws {
    let engine = AVAudioEngine()
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
    try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 256)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 256))
    let audio = DesktopAudio(engine: engine)
    func feed(_ samples: [Int16]) {
        samples.withUnsafeBufferPointer { audio.append($0, sampleRate: 48_000, channels: 2) }
    }
    feed([128, 256])
    #expect(!engine.isRunning)
    audio.setEnabled(true)
    feed([16_384, -8_192, 1_024, 512])
    try #require(engine.isRunning)
    try #require(try engine.renderOffline(1, to: buffer) == .success)
    let output = try #require(buffer.floatChannelData)
    #expect(output[0][0] == 0.5 && output[1][0] == -0.25)
    audio.setEnabled(false)
    #expect(!engine.isRunning)
    feed([256, 512])
    audio.setEnabled(true)
    feed([-16_384, 8_192])
    try #require(try engine.renderOffline(2, to: buffer) == .success)
    #expect(output[0][0] == -0.5 && output[1][0] == 0.25)
    #expect(output[0][1] == 0 && output[1][1] == 0)
}
#endif
