#if canImport(CSheprdrRDP)
import AudioToolbox
import AVFAudio
import Foundation
import Testing
@testable import SheprdrCompanion

@Test func voiceProcessingUsesMinimumDuckingBeforeStartingTheMicrophone() throws {
    let unit = try MacMicrophone.makeVoiceUnit()
    defer { AudioComponentInstanceDispose(unit) }
    var config = AUVoiceIOOtherAudioDuckingConfiguration(mEnableAdvancedDucking: true, mDuckingLevel: .max)
    var size = UInt32(MemoryLayout.size(ofValue: config))
    let result = AudioUnitGetProperty(unit, kAUVoiceIOProperty_OtherAudioDuckingConfiguration,
                                      kAudioUnitScope_Global, 0, &config, &size)
    try #require(result == noErr)
    #expect(!config.mEnableAdvancedDucking.boolValue)
    #expect(config.mDuckingLevel == .min)
}

@Test @MainActor func missingMacMicrophoneCannotStartOrChooseAnotherDevice() {
    let input = MacMicrophone()
    let missing = MicrophoneDevice(id: 0, uid: "not-attached", name: "Missing")
    #expect(!input.running)
    #expect(throws: MicrophoneProblem.self) {
        try input.start(missing, rate: 44100) { _, _ in Issue.record("Unexpected microphone audio") }
    }
    input.stop()
    #expect(!input.running)
}

@Test func microphoneConvertsContinuousMacAudioToNegotiatedMonoPCM() throws {
    let source = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000,
                                           channels: 1, interleaved: true))
    let input = try #require(AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 4096))
    input.frameLength = input.frameCapacity
    let samples = try #require(input.int16ChannelData)[0]
    samples.initialize(repeating: 2048, count: 4096)
    for rate: UInt32 in [44100, 16000, 48000] {
        let converter = try MicrophoneConverter(source: source, rate: rate)
        var output: [Int16] = []
        for _ in 0..<20 {
            try converter.convert(input) { output.append(contentsOf: $0) }
        }
        // Allow the converter's filter to retain a short tail between callbacks.
        #expect(abs(output.count - 20 * 4096 * Int(rate) / 48000) < 128)
        #expect(output.dropFirst(128).allSatisfy { abs(Int($0) - 2048) < 16 })
    }
}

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

// Each tick is 10 ms. Simulate late packets and two consecutive 120 ms bursts.
@Test(arguments: [[1, 1, 0, 0, 0, 4, 1, 0, 0, 3, 1, 1], [12, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 12]])
func rdpVideoAudioPlaysDelayedAndBatchedPacketsOnceInOrder(arrivals: [Int]) throws {
    let engine = AVAudioEngine()
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
    try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 480)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
    let audio = DesktopAudio(engine: engine)
    defer { audio.setEnabled(false) }
    let receiver = audio.rdpReceiver
    let receive = try #require(receiver.receive)
    audio.setEnabled(true)
    // Give every frame a unique value so even a one-frame skip or repeat is visible.
    let total = arrivals.reduce(0, +) * 480
    var sent = 0
    var played = 0
    var leadingSilence = 0
    for packets in arrivals + Array(repeating: 0, count: 20) {
        for _ in 0..<packets {
            let packet = (1...480).flatMap { [Int16(sent + $0), -Int16(sent + $0)] }
            packet.withUnsafeBufferPointer {
                receive(receiver.context, $0.baseAddress, $0.count, 48_000, 2)
            }
            sent += 480
        }
        try #require(try engine.renderOffline(480, to: buffer) == .success)
        let output = try #require(buffer.floatChannelData)
        for frame in 0..<480 {
            if played == 0 && output[0][frame] == 0 && output[1][frame] == 0 {
                leadingSilence += 1
                continue
            }
            let expected = played < total ? Float(played + 1) / 32_768 : 0
            if output[0][frame] != expected || output[1][frame] != -expected {
                Issue.record("Gap, repeat or skipped audio at frame \(played)")
                return
            }
            if played < total { played += 1 }
        }
    }
    #expect(leadingSilence <= 6 * 480)
    #expect(played == total)
}

@Test func desktopAudioRDPReceiverCopiesBorrowedSamplesAndStopsOnTransportExit() throws {
    let engine = AVAudioEngine()
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
    try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 441)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 441))
    let audio = DesktopAudio(engine: engine)
    defer { audio.setEnabled(false) }
    let receiver = audio.rdpReceiver
    let receive = try #require(receiver.receive)
    var packet: [Int16] = [-8192, 16384, 256, 128]
    func feed() {
        packet.withUnsafeBufferPointer { receive(receiver.context, $0.baseAddress, $0.count, 44_100, 2) }
    }
    feed()
    #expect(!engine.isRunning)
    audio.setEnabled(true)
    feed()
    packet[0] = 0
    // The two-frame sound must play after the 60 ms reserve even with no further input.
    for _ in 0..<6 {
        try #require(try engine.renderOffline(441, to: buffer) == .success)
        let output = try #require(buffer.floatChannelData)
        #expect(output[0][0] == 0 && output[1][0] == 0)
    }
    try #require(try engine.renderOffline(1, to: buffer) == .success)
    let output = try #require(buffer.floatChannelData)
    #expect(output[0][0] == -0.25 && output[1][0] == 0.5)
    receive(receiver.context, nil, 0, 0, 0)
    feed()
    #expect(!engine.isRunning)
}

@Test func desktopAudioMixesOnlyRecentFramesAndMutingOneSessionLeavesTheOtherPlaying() throws {
    let engine = AVAudioEngine()
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
    try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 256)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 256))
    let first = DesktopAudio(engine: engine)
    let second = DesktopAudio(engine: engine)
    first.setEnabled(true)
    second.setEnabled(true)
    let stale: [Int16] = [16_384, -16_384]
    stale.withUnsafeBufferPointer { first.append($0, sampleRate: 48_000, channels: 2) }
    let recent = [Int16](repeating: 8192, count: 4800 * 2) // 100 ms at 48 kHz.
    recent.withUnsafeBufferPointer { first.append($0, sampleRate: 48_000, channels: 2) }
    let other: [Int16] = [4096, -4096, 8192, -8192]
    other.withUnsafeBufferPointer { second.append($0, sampleRate: 48_000, channels: 2) }
    try #require(try engine.renderOffline(1, to: buffer) == .success)
    let output = try #require(buffer.floatChannelData)
    #expect(output[0][0] == 0.375 && output[1][0] == 0.125)
    first.setEnabled(false)
    try #require(engine.isRunning)
    try #require(try engine.renderOffline(1, to: buffer) == .success)
    #expect(output[0][0] == 0.25 && output[1][0] == -0.25)
    second.setEnabled(false)
    #expect(!engine.isRunning)
}
#endif
