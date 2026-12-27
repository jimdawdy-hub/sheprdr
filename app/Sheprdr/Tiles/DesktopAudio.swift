#if canImport(CSheprdrRDP)
import AVFAudio
import Foundation

/// A native session feeds interleaved signed PCM from its transport thread.
final class DesktopAudio: @unchecked Sendable {
    private static let sharedEngine = AVAudioEngine()
    private static let graph = NSLock()
    private let offlineEngine: AVAudioEngine?
    private var engine: AVAudioEngine { offlineEngine ?? Self.sharedEngine }
    private var enabled = false
    private var source: (node: AVAudioSourceNode, pcm: PCM)?

    init(engine: AVAudioEngine? = nil) { offlineEngine = engine }

    deinit { setEnabled(false) }

    func setEnabled(_ enabled: Bool) {
        Self.graph.withLock {
            self.enabled = enabled
            if !enabled { detach() }
        }
    }

    private func detach() {
        guard let source else { return }
        engine.detach(source.node)
        self.source = nil
        if !engine.attachedNodes.contains(where: { $0 is AVAudioSourceNode }) { engine.stop() }
    }

    func append(_ samples: UnsafeBufferPointer<Int16>, sampleRate: Int, channels: Int) {
        guard (8_000...96_000).contains(sampleRate), (1...2).contains(channels),
              !samples.isEmpty, samples.count % channels == 0 else { return }
        Self.graph.withLock {
            guard enabled else { return }
            if source?.pcm.rate != sampleRate || source?.pcm.channels != channels {
                detach()
                let count = AVAudioChannelCount(channels)
                guard let input = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(sampleRate),
                                                channels: count, interleaved: true),
                      let output = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate),
                                                 channels: count) else { return }
                let pcm = PCM(rate: sampleRate, channels: channels)
                let node = AVAudioSourceNode(format: input) { _, _, frames, data in
                    pcm.render(frames: Int(frames), into: data.pointee.mBuffers)
                }
                engine.attach(node)
                engine.connect(node, to: engine.mainMixerNode, format: output)
                source = (node, pcm)
            }
            source?.pcm.append(samples)
            if !engine.isRunning {
                do { try engine.start() } catch { detach() }
            }
        }
    }

    private final class PCM {
        let rate: Int
        let channels: Int
        private let lock = NSLock()
        private let capacity: Int
        private var samples: [Int16] = []

        init(rate: Int, channels: Int) {
            self.rate = rate
            self.channels = channels
            capacity = (rate / 10) * channels // Keep the latest 100 ms after a network burst.
            samples.reserveCapacity(capacity)
        }

        func append(_ input: UnsafeBufferPointer<Int16>) {
            lock.withLock {
                let newest = input.suffix(capacity)
                samples.removeFirst(max(0, samples.count + newest.count - capacity))
                samples.append(contentsOf: newest)
            }
        }

        func render(frames: Int, into buffer: AudioBuffer) -> OSStatus {
            let count = frames * channels
            guard let data = buffer.mData, buffer.mDataByteSize >= count * 2 else { return -50 }
            memset(data, 0, count * 2)
            // The real-time thread must never wait for the producer.
            guard lock.try() else { return 0 }
            defer { lock.unlock() }
            let copied = min(count, samples.count)
            if copied > 0 {
                samples.withUnsafeBytes { data.copyMemory(from: $0.baseAddress!, byteCount: copied * 2) }
                samples.removeFirst(copied)
            }
            return 0
        }
    }
}
#endif
