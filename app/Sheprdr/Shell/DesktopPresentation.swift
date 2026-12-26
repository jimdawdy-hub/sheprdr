import CoreGraphics
import Foundation

/// One connection generation, driven by the workspace's monotonic clock.
struct DesktopPresentation {
    var watchdog = DesktopWatchdog()
    var nextObservation: TimeInterval = 0
    private var visible = false
    private var thumbnail = false
    private var lastRevision: UInt64 = 0
    private var lastArrival: TimeInterval?
    private var lastScheduled: TimeInterval?
    private var pending: (size: CGSize, deadline: TimeInterval)?
    private var requested: CGSize?

    private var activeInterval: TimeInterval { thumbnail ? 1.0 / 15 : 1.0 / 60 }

    mutating func shouldPresent(revision: UInt64, visible: Bool, thumbnail: Bool,
                                streaming: Bool, now: TimeInterval) -> Bool {
        self.visible = visible
        self.thumbnail = thumbnail
        guard visible else {
            lastScheduled = nil
            return false
        }
        guard revision != 0 else { return false }
        let fresh = revision != lastRevision || lastScheduled == nil
        // Moonlight may still have queued frames when its last arrival is unchanged.
        guard fresh || streaming else { return false }
        let step = fresh ? activeInterval : interval(now: now)
        let due = lastScheduled.map { $0 + step } ?? now
        guard now + 1e-9 >= due else { return false }
        // Preserve cadence across timer jitter without catching up a long stall in a burst.
        lastScheduled = max(due, now - 0.001)
        if fresh {
            lastRevision = revision
            lastArrival = now
        }
        return true
    }

    func interval(now: TimeInterval) -> TimeInterval {
        guard visible else { return 0.25 }
        guard let lastArrival, now - lastArrival < 0.5 else { return 0.1 }
        return activeInterval
    }

    mutating func resize(for pixels: CGSize?, now: TimeInterval) -> CGSize? {
        guard let pixels, let size = Self.displaySize(pixels) else {
            pending = nil
            requested = nil
            return nil
        }
        guard size != requested else {
            pending = nil
            return nil
        }
        guard let pending, pending.size == size else {
            pending = (size, now + 0.3)
            return nil
        }
        guard now >= pending.deadline else { return nil }
        self.pending = nil
        requested = size
        return size
    }

    private static func displaySize(_ pixels: CGSize) -> CGSize? {
        let width = pixels.width, height = pixels.height
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        // FreeRDP channels/disp.h bounds both axes to 200...8192 and requires an even width.
        let longer = max(width, height)
        let ratio = min(width, height) / longer
        let major = min(8192, max(longer, 200 / ratio))
        let minor = max(200, major * ratio)
        let (w, h) = width >= height ? (major, minor) : (minor, major)
        return CGSize(width: Int(w.rounded()) & ~1, height: Int(h.rounded()))
    }
}
