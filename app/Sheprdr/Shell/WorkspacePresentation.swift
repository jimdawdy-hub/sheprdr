import Foundation

enum WorkspaceFirstUse {
    static func shouldOpenSetup(at url: URL, hasGuests: Bool, defaults: UserDefaults) -> Bool {
        let key = "workspaceOpened:" + url.standardizedFileURL.path
        let previouslyOpened = defaults.bool(forKey: key)
        defaults.set(true, forKey: key)
        return !hasGuests && !previouslyOpened
    }
}

enum GuestGridLayout {
    static func frames(count: Int, available: CGSize) -> [CGRect] {
        guard count > 0, available.width > 0, available.height > 0 else { return [] }
        let gap: CGFloat = 10
        let maximumColumns = max(1, Int((available.width + gap) / (280 + gap)))
        // Choose the arrangement that leaves the most usable 16:10 video per tile.
        func videoWidth(columns: Int) -> CGFloat {
            let rows = (count + columns - 1) / columns
            let width = (available.width + gap) / CGFloat(columns) - gap
            let height = max(205, (available.height + gap) / CGFloat(rows) - gap)
            return min(width - 12, (height - 92) * 1.6)
        }
        let columns = (1...min(count, maximumColumns)).max { videoWidth(columns: $0) < videoWidth(columns: $1) } ?? 1
        let rows = (count + columns - 1) / columns
        let height = max(205, (available.height + gap) / CGFloat(rows) - gap)
        let width = (available.width + gap) / CGFloat(columns) - gap
        return (0..<count).map { index in
            let row = index / columns
            let column = index % columns + max(0, (row + 1) * columns - count)
            return CGRect(x: CGFloat(column) * (width + gap), y: CGFloat(row) * (height + gap),
                          width: width, height: height)
        }
    }
}
