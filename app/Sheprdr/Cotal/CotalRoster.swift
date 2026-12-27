import Foundation

struct CotalRosterStream {
    private struct Envelope: Decodable {
        struct Target: Decodable { let space: String? }

        struct Payload: Decodable {
            struct Connection: Decodable {
                let connected: Bool
                let errorReported: Bool?
                let warningReported: Bool?
            }

            let filter: String?
            let agents: [CotalRoster.Agent]?
            let connection: Connection?
            let connected: Bool?
            let errorReported: Bool?
            let warningReported: Bool?
            let reason: String?
        }

        let schemaVersion: Int
        let stream: String
        let type: String
        let receivedAt: String?
        let target: Target?
        let data: Payload?

        var timestamp: Date? {
            guard let receivedAt else { return nil }
            return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(receivedAt))
                ?? (try? Date.ISO8601FormatStyle().parse(receivedAt))
        }
    }

    private let space: String
    private let maximumRecordBytes: Int
    private let decoder = JSONDecoder()
    private var pending = Data()
    private var discarding = false
    private(set) var roster = CotalRoster()

    init(space: String, maximumRecordBytes: Int = 1_048_576) {
        self.space = space
        self.maximumRecordBytes = max(1, maximumRecordBytes)
    }

    mutating func append(_ bytes: Data) {
        var start = bytes.startIndex
        while let newline = bytes[start...].firstIndex(of: 10) {
            appendSegment(bytes[start..<newline], endsRecord: true)
            start = bytes.index(after: newline)
        }
        appendSegment(bytes[start...], endsRecord: false)
    }

    mutating func disconnected(_ issue: CotalRoster.Issue? = nil) {
        pending.removeAll(keepingCapacity: false)
        discarding = false
        roster.connected = false
        if issue == .watchExited(0), roster.issue != nil { return }
        stale(issue ?? .observerEnded)
    }

    private mutating func stale(_ reason: CotalRoster.Issue) {
        roster.availability = .stale
        roster.issue = reason
    }

    private mutating func appendSegment(_ bytes: Data, endsRecord: Bool) {
        if discarding {
            if endsRecord { discarding = false }
            return
        }
        guard bytes.count <= maximumRecordBytes - pending.count else {
            pending.removeAll(keepingCapacity: false)
            discarding = !endsRecord
            stale(.oversizedRecord(maximumRecordBytes))
            return
        }
        pending.append(contentsOf: bytes)
        if endsRecord {
            if !pending.isEmpty { consumeRecord() }
            pending.removeAll(keepingCapacity: true)
        }
    }

    private mutating func consumeRecord() {
        guard let record = try? decoder.decode(Envelope.self, from: pending) else {
            stale(.malformedRecord)
            return
        }
        guard record.stream == "watch" else { return }
        if let observedSpace = record.target?.space {
            guard observedSpace == space else { return }
        } else {
            guard record.type == "error" || record.type == "end" else { return }
        }
        guard record.schemaVersion == 1 else {
            stale(.unsupportedSchema(record.schemaVersion))
            return
        }

        switch record.type {
        case "snapshot":
            guard let payload = record.data, payload.filter == "roster" else { return }
            roster.connected = payload.connection?.connected
            guard let connection = payload.connection else { return stale(.malformedRecord) }
            guard connection.connected else { return stale(.connectionLost) }
            guard connection.errorReported != true else { return stale(.connectionError) }
            guard let agents = payload.agents else { return stale(.malformedRecord) }
            var seen: Set<String> = []
            roster = CotalRoster(connected: true, warningReported: connection.warningReported == true,
                                 availability: .current, agents: agents.filter { seen.insert($0.id).inserted },
                                 lastSnapshotAt: record.timestamp ?? Date())
        case "connection":
            roster.connected = record.data?.connected
            guard let connected = roster.connected else { return stale(.malformedRecord) }
            guard connected else { return stale(.connectionLost) }
            if record.data?.errorReported == true { stale(.connectionError) }
            if let warning = record.data?.warningReported { roster.warningReported = warning }
        case "gap":
            // The watch stream also reports gaps in retained feed entries.
            // Connection gaps alone invalidate a roster snapshot.
            if record.data?.reason?.hasPrefix("Observer connection changed") == true {
                stale(.observerGap)
            }
        case "error", "end":
            roster.connected = false
            stale(record.type == "error" ? .observerError : .observerEnded)
        default:
            break
        }
    }
}
