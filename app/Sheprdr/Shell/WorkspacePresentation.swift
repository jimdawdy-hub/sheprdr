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
    enum Mode: String, CaseIterable {
        case grid = "Grid"
        case hero = "Hero + Filmstrip"
        case split = "2-Up Split"
    }

    static func frames(count: Int, available: CGSize, mode: Mode = .grid) -> [CGRect] {
        guard count > 0, available.width > 0, available.height > 0 else { return [] }
        let gap: CGFloat = 10
        if mode == .hero, count > 1 {
            let height = floor(available.height * 0.74)
            let width = (available.width + gap) / CGFloat(count - 1) - gap
            return [CGRect(x: 0, y: 0, width: available.width, height: height)] + (0..<(count - 1)).map {
                CGRect(x: CGFloat($0) * (width + gap), y: height + gap, width: width,
                       height: max(0, available.height - height - gap))
            }
        }
        if mode == .split, count == 2 {
            let width = (available.width - gap) / 2
            return [CGRect(x: 0, y: 0, width: width, height: available.height),
                    CGRect(x: width + gap, y: 0, width: width, height: available.height)]
        }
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
