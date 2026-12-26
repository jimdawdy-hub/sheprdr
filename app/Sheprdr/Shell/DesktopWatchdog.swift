import Foundation

/// One connection generation. All timestamps use monotonic uptime in seconds.
struct DesktopWatchdog {
    enum Mode { case off, idle, change }

    private(set) var mode: Mode = .off
    private var armedAt: TimeInterval = 0
    private var latestDamage: TimeInterval?
    private var fingerprint: UInt64?
    private var lastChange: TimeInterval?

    mutating func arm(_ mode: Mode, now: TimeInterval) {
        self.mode = mode
        armedAt = now
    }

    mutating func arm(_ mode: Mode, now: TimeInterval, lastDamageTime: TimeInterval?, visualFingerprint: UInt64?) {
        // The picture can change between timer samples. Prime it without firing the previous watch.
        self.mode = .off
        if lastDamageTime == nil && visualFingerprint == nil {
            fingerprint = nil
        } else {
            _ = observe(lastDamageTime: lastDamageTime, visualFingerprint: visualFingerprint, now: now)
        }
        arm(mode, now: now)
    }

    mutating func observe(lastDamageTime: TimeInterval?, visualFingerprint: UInt64?, now: TimeInterval) -> Mode? {
        let newerDamage = lastDamageTime.flatMap { stamp -> TimeInterval? in
            guard stamp.isFinite, stamp >= 0, stamp > (latestDamage ?? -1) else { return nil }
            return stamp
        }
        var changed = false
        if let visualFingerprint {
            // A video stream may deliver the same picture sixty times a second.
            if let fingerprint, fingerprint != visualFingerprint {
                lastChange = now
                changed = true
            } else if lastChange == nil {
                lastChange = newerDamage ?? now
            }
        } else if let newerDamage {
            changed = lastChange != nil && newerDamage > armedAt
            lastChange = max(lastChange ?? newerDamage, newerDamage)
        }
        if let newerDamage { latestDamage = newerDamage }
        if visualFingerprint != nil || lastDamageTime != nil { fingerprint = visualFingerprint }

        guard let lastChange else { return nil }
        let idle = now - max(lastChange, armedAt) >= 30
        guard (mode == .change && changed) || (mode == .idle && idle) else { return nil }
        defer { mode = .off }
        return mode
    }

    func activity(now: TimeInterval) -> String {
        guard let lastChange, now - lastChange >= 30 else { return "Active" }
        let seconds = Int(now - lastChange)
        return seconds < 60 ? "Idle \(seconds)s" : "Idle \(seconds / 60)m"
    }
}
