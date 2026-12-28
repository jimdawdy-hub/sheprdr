#if canImport(CSheprdrRDP)
import AVFAudio
import Foundation

// One converter per capture. Keep its filter state across hardware callbacks.
final class MicrophoneConverter {
    private let converter: AVAudioConverter?
    private var output: AVAudioPCMBuffer?

    init(source: AVAudioFormat, rate: UInt32) throws {
        guard source.channelCount == 1, source.commonFormat == .pcmFormatInt16,
              source.sampleRate > 0, (8000...48000).contains(rate) else { throw MicrophoneProblem.capture }
        if source.sampleRate == Double(rate) {
            converter = nil
            return
        }
        guard let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(rate),
                                         channels: 1, interleaved: true),
              let resampler = AVAudioConverter(from: source, to: target) else { throw MicrophoneProblem.capture }
        resampler.primeMethod = .none
        converter = resampler
    }

    func convert(_ input: AVAudioPCMBuffer, _ send: (UnsafeBufferPointer<Int16>) -> Void) throws {
        var pcm = input
        if let converter {
            let ratio = converter.outputFormat.sampleRate / converter.inputFormat.sampleRate
            let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * ratio)) + 128
            if output == nil || output!.frameCapacity < capacity {
                output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity)
            }
            guard let output else { throw MicrophoneProblem.capture }
            output.frameLength = 0
            var supplied = false
            let result = converter.convert(to: output, error: nil) { _, status in
                if supplied {
                    status.pointee = .noDataNow
                    return nil
                }
                supplied = true
                status.pointee = .haveData
                return input
            }
            guard result != .error && supplied else { throw MicrophoneProblem.capture }
            pcm = output
        }
        guard let samples = pcm.int16ChannelData else { throw MicrophoneProblem.capture }
        if pcm.frameLength > 0 { send(UnsafeBufferPointer(start: samples[0], count: Int(pcm.frameLength))) }
    }
}
#endif
