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

    func append(_ samples: UnsafeBufferPointer<Int16>, sampleRate: Int, channels: Int, rdp: Bool = false) {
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
                let pcm = PCM(rate: sampleRate, channels: channels, rdp: rdp)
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
        private let lead: Int
        private var pending: [Int16] = []

        // Only the render thread touches these, even while the transport is writing.
        private var samples: [Int16] = []
        private var offset = 0
        private var waiting: Int

        init(rate: Int, channels: Int, rdp: Bool) {
            self.rate = rate
            self.channels = channels
            // FreeRDP allows 200 ms bursts. Keep Moonlight's immediate start and 100 ms limit.
            capacity = (rate / (rdp ? 5 : 10)) * channels
            lead = rdp ? (rate * 60 / 1000) * channels : 0
            waiting = lead
            pending.reserveCapacity(capacity)
            samples.reserveCapacity(capacity)
        }

        func append(_ input: UnsafeBufferPointer<Int16>) {
            lock.withLock {
                let newest = input.suffix(capacity)
                pending.removeFirst(max(0, pending.count + newest.count - capacity))
                pending.append(contentsOf: newest)
            }
        }

        private func collect() {
            guard lock.try() else { return }
            defer { lock.unlock() }
            guard !pending.isEmpty else { return }
            let overflow = samples.count + pending.count - capacity
            if overflow > 0 {
                samples.removeFirst(max(offset, overflow))
                offset = 0
            }
            samples.append(contentsOf: pending)
            pending.removeAll(keepingCapacity: true)
        }

        func render(frames: Int, into buffer: AudioBuffer) -> OSStatus {
            let count = frames * channels
            guard let data = buffer.mData, buffer.mDataByteSize >= count * 2 else { return -50 }
            memset(data, 0, count * 2)
            collect()
            let available = samples.count - offset
            guard available > 0 else { waiting = lead; return 0 }
            // Start or resume with a small reserve. Count down in rendered samples so a
            // short notification still plays even if no more packets arrive.
            let silence = available >= lead ? 0 : min(waiting, count)
            if silence == count { waiting -= silence; return 0 }
            let copied = min(count - silence, available)
            samples.withUnsafeBytes {
                data.advanced(by: silence * 2).copyMemory(from: $0.baseAddress! + offset * 2,
                                                         byteCount: copied * 2)
            }
            offset += copied
            waiting = silence + copied < count ? lead : 0
            return 0
        }
    }
}
#endif
