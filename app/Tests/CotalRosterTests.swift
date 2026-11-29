import Foundation
import Testing
@testable import SheprdrCompanion

struct CotalRosterTests {
    @Test func malformedAgentLeavesThePreviousSnapshotStale() throws {
        var stream = try connectedStream()
        stream.append(try snapshot(agents: [["id": "next", "name": "Next"], ["id": 123, "name": "Broken"]]))

        #expect(stream.roster.availability == .stale)
        #expect(stream.roster.agents.map(\.id) == ["first"])
    }

    @Test func disconnectedSnapshotLeavesThePreviousAgentsStale() throws {
        var stream = try connectedStream()
        stream.append(try snapshot(agents: [["id": "next", "name": "Next"]], connected: false))

        #expect(stream.roster.availability == .stale)
        #expect(stream.roster.agents.map(\.id) == ["first"])
    }

    @Test func connectionGapLeavesThePreviousAgentsStale() throws {
        var stream = try connectedStream()
        stream.append(try record("gap", data: [
            "reason": "Observer connection changed; complete history across the transition is not established.",
        ]))

        #expect(stream.roster.availability == .stale)
        #expect(stream.roster.agents.map(\.id) == ["first"])
    }

    @Test(arguments: ["error", "end"])
    func observerTerminationLeavesThePreviousAgentsStale(_ type: String) throws {
        var stream = try connectedStream()
        stream.append(try record(type, space: nil, data: [:]))

        #expect(stream.roster.availability == .stale)
        #expect(stream.roster.agents.map(\.id) == ["first"])
    }

    @Test func unsupportedSchemaLeavesThePreviousSnapshotStale() throws {
        var stream = try connectedStream()
        stream.append(try snapshot(agents: [["id": "next", "name": "Next"]], version: 2))

        #expect(stream.roster.availability == .stale)
        #expect(stream.roster.agents.map(\.id) == ["first"])
    }

    private func connectedStream() throws -> CotalRosterStream {
        var stream = CotalRosterStream(space: "main")
        stream.append(try snapshot(agents: [["id": "first", "name": "First"]]))
        try #require(stream.roster.availability == .current)
        return stream
    }

    private func snapshot(agents: [[String: Any]], connected: Bool = true, version: Int = 1) throws -> Data {
        try record("snapshot", version: version, data: [
            "kind": "observation-metadata",
            "filter": "roster",
            "agents": agents,
            "connection": ["connected": connected, "errorReported": !connected],
        ])
    }

    private func record(_ type: String, space: String? = "main", version: Int = 1,
                        data: [String: Any]) throws -> Data {
        let target = space.map { ["space": $0] } ?? [:]
        return try JSONSerialization.data(withJSONObject: [
            "schemaVersion": version,
            "stream": "watch",
            "type": type,
            "target": target,
            "receivedAt": "2026-01-01T00:00:00.000Z",
            "data": data,
        ]) + Data([10])
    }
}
