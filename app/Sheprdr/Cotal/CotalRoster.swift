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
            let reason: String?
        }

        let schemaVersion: Int
        let stream: String
        let type: String
        let target: Target?
        let data: Payload?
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

    mutating func disconnected() {
        pending.removeAll(keepingCapacity: false)
        discarding = false
        roster.connected = false
        roster.availability = .stale
    }

    private mutating func appendSegment(_ bytes: Data, endsRecord: Bool) {
        if discarding {
            if endsRecord { discarding = false }
            return
        }
        guard bytes.count <= maximumRecordBytes - pending.count else {
            pending.removeAll(keepingCapacity: false)
            discarding = !endsRecord
            roster.availability = .stale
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
            roster.availability = .stale
            return
        }
        guard record.stream == "watch" else { return }
        if let observedSpace = record.target?.space {
            guard observedSpace == space else { return }
        } else {
            guard record.type == "error" || record.type == "end" else { return }
        }
        guard record.schemaVersion == 1 else {
            roster.availability = .stale
            return
        }

        switch record.type {
        case "snapshot":
            guard let payload = record.data, payload.filter == "roster" else { return }
            roster.connected = payload.connection?.connected
            guard payload.connection?.connected == true, payload.connection?.errorReported != true,
                  let agents = payload.agents else {
                roster.availability = .stale
                return
            }
            var seen: Set<String> = []
            roster = CotalRoster(connected: true, warningReported: payload.connection?.warningReported == true, availability: .current, agents: agents.filter { seen.insert($0.id).inserted })
        case "connection":
            roster.connected = record.data?.connected
            if record.data?.connected != true || record.data?.errorReported == true {
                roster.availability = .stale
            }
        case "gap":
            // The watch stream also reports gaps in retained feed entries.
            // Connection gaps alone invalidate a roster snapshot.
            if record.data?.reason?.hasPrefix("Observer connection changed") == true {
                roster.availability = .stale
            }
        case "error", "end":
            roster.connected = false
            roster.availability = .stale
        default:
            break
        }
    }
}
