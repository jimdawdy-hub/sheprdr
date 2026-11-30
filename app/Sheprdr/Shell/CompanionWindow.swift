enum CompanionWindowMatch: Equatable {
    case missing
    case ambiguous
    case unique(Int)
}

struct CompanionWindowID: Codable, Equatable {
    let bundleID: String
    let title: String

    func match(in windows: [CompanionWindowID]) -> CompanionWindowMatch {
        var match: Int?
        for (index, window) in windows.enumerated() where self == window {
            guard match == nil else { return .ambiguous }
            match = index
        }
        return match.map(CompanionWindowMatch.unique) ?? .missing
    }
}

struct CompanionTrialEntry: Decodable, Equatable {
    let name: String
    let window: CompanionWindowID
}
