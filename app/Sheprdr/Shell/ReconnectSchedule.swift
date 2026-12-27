#if canImport(CSheprdrRDP)
struct ReconnectSchedule {
    private var delay = 2

    mutating func retry(after status: NativeDesktopStatus, transient: Bool) -> Int? {
        guard case .failed = status, transient else { return nil }
        defer { delay = min(30, delay * 2) }
        return delay
    }

    mutating func connected() { delay = 2 }
}
#endif
