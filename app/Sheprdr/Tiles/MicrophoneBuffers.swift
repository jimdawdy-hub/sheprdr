import Foundation

// One real-time producer, one serial converter. Retain the slot while the
// converter works, but let the audio thread fill the next slot concurrently.
final class MicrophoneBuffers<Buffer: AnyObject> {
    private let lock = NSLock()
    private let buffers: [Buffer]
    private var times: [UInt64]
    private var first = 0
    private var count = 0

    init(_ buffers: [Buffer]) {
        self.buffers = buffers
        times = Array(repeating: 0, count: buffers.count)
    }

    func offer(at time: UInt64, render: (Buffer) -> Bool) -> Bool {
        guard lock.try() else { return false }
        defer { lock.unlock() }
        guard count < buffers.count else { return false }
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
        if now - time < 100 { convert(buffer, time) }
        lock.withLock {
            first = (first + 1) % buffers.count
            count -= 1
        }
        return true
    }
}
