struct CotalRoster: Equatable {
    enum Availability: Equatable, Sendable {
        case loading
        case current
        case stale
    }

    struct Agent: Decodable, Equatable {
        let id: String
        let name: String
        let reportedStatus: String?
        let activity: String?
    }

    var availability: Availability = .loading
    var agents: [Agent] = []
}
