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

    enum Health: String { case connecting = "Connecting", healthy = "Healthy", degraded = "Degraded", disconnected = "Disconnected" }

    var connected: Bool?
    var warningReported = false
    var health: Health {
        guard let connected else { return .connecting }
        guard connected else { return .disconnected }
        return warningReported || availability != .current ? .degraded : .healthy
    }

    var availability: Availability = .loading
    var agents: [Agent] = []
}
