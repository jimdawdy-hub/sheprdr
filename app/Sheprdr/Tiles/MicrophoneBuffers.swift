import Foundation

struct MicrophoneCaptureStats {
    var frames: UInt32 = 0
    var largest: UInt32 = 0
    var dropped = 0
}

// One real-time producer, one serial converter. Retain the slot while the
// converter works, but let the audio thread fill the next slot concurrently.
final class MicrophoneBuffers<Buffer: AnyObject> {
    private let lock = NSLock()
    private let buffers: [Buffer]
    private var times: [UInt64]
    private var first = 0
    private var count = 0
    private var stats = MicrophoneCaptureStats()
    private var busyDrops = 0 // Only the single producer touches this counter.

    var statistics: MicrophoneCaptureStats { lock.withLock { stats } }

    init(_ buffers: [Buffer]) {
        self.buffers = buffers
        times = Array(repeating: 0, count: buffers.count)
    }

    func offer(at time: UInt64, frames: UInt32 = 0, render: (Buffer) -> Bool) -> Bool {
        guard lock.try() else {
            busyDrops += 1
            return false
        }
        defer { lock.unlock() }
        stats.frames = frames
        stats.largest = max(stats.largest, frames)
        stats.dropped += busyDrops
        busyDrops = 0
        guard count < buffers.count else {
            stats.dropped += 1
            return false
        }
        let index = (first + count) % buffers.count
        guard render(buffers[index]) else { return false }
        times[index] = time
        count += 1
        return true
    }

    func take(at now: UInt64, convert: (Buffer, UInt64) -> Void) -> Bool {
        lock.lock()
        guard count > 0, now >= times[first] else {
            lock.unlock()
            return false
        }
        let buffer = buffers[first]
        let time = times[first]
        lock.unlock()
        let expired = now - time >= 100
        if !expired { convert(buffer, time) }
        lock.withLock {
            if expired { stats.dropped += 1 }
            first = (first + 1) % buffers.count
            count -= 1
        }
        return true
    }
}
