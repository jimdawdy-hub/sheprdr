import Foundation
import Testing
@testable import SheprdrCompanion

struct CotalRosterWireTests {
    @Test func handlesSplitUTF8AndMultipleRecords() throws {
        let first = snapshot(agents: #"[{"id":"one","name":"α😀","reportedStatus":"custom"}]"#)
        let emoji = try #require(first.range(of: Data("😀".utf8)))
        let boundary = emoji.lowerBound + 2
        var stream = CotalRosterStream(space: "main")

        stream.append(Data(first.prefix(boundary)))
        #expect(stream.roster.availability == .loading)
        let retention = record("gap", #"{"reason":"Entries left the bounded observer window.","entriesNoLongerInWindow":1}"#)
        stream.append(Data(first.dropFirst(boundary)) + retention)

        #expect(stream.roster.availability == .current)
        #expect(stream.roster.agents.map(\.name) == ["α😀"])
        #expect(stream.roster.agents.first?.reportedStatus == "custom")
        #expect(stream.roster.agents.first?.activity == nil)
    }

    @Test func requiresAFreshConnectedSnapshotAfterConnectionLoss() {
        var stream = CotalRosterStream(space: "main")
        stream.append(snapshot(agents: #"[{"id":"one","name":"First"},{"id":"one","name":"First"}]"#))
        #expect(stream.roster.agents.map(\.id) == ["one"])
        stream.append(record("connection", #"{"connected":false,"errorReported":false}"#))
        stream.append(record("connection", #"{"connected":true,"errorReported":false}"#))
        #expect(stream.roster.availability == .stale)
        #expect(stream.roster.agents.map(\.id) == ["one"])

        stream.append(snapshot(agents: "[]"))
        #expect(stream.roster.availability == .current)
        #expect(stream.roster.agents.isEmpty)
    }

    @Test func ignoresSnapshotsFromAnotherSpaceOrView() {
        var stream = CotalRosterStream(space: "main")
        let agents = #"[{"id":"other","name":"Other"}]"#
        stream.append(snapshot(agents: agents, space: "other"))
        stream.append(snapshot(agents: agents, filter: "messages"))
        #expect(stream.roster.agents.isEmpty)
        #expect(stream.roster.availability != .current)
    }

    @Test func dropsOversizedRecordAndResumesAtNextNewline() {
        var stream = CotalRosterStream(space: "main", maximumRecordBytes: 500)
        stream.append(Data(repeating: 0x78, count: 600))
        stream.append(Data("trailer\n".utf8) + snapshot(agents: #"[{"id":"next","name":"Next"}]"#))
        #expect(stream.roster.agents.map(\.id) == ["next"])
        #expect(stream.roster.availability == .current)
    }

    @Test func discardsAnIncompleteRecordWhenChildExits() {
        var stream = CotalRosterStream(space: "main")
        stream.append(Data("{\"schemaVersion\":".utf8))
        stream.disconnected()
        stream.append(snapshot(agents: #"[{"id":"next","name":"Next"}]"#))
        #expect(stream.roster.agents.map(\.id) == ["next"])
        #expect(stream.roster.availability == .current)
    }

    private func snapshot(agents: String, space: String = "main", filter: String = "roster") -> Data {
        record("snapshot", #"{"kind":"observation-metadata","filter":"\#(filter)","agents":\#(agents),"connection":{"connected":true,"errorReported":false,"warningReported":false}}"#, space: space)
    }

    private func record(_ type: String, _ data: String, space: String = "main") -> Data {
        let line = #"{"schemaVersion":1,"stream":"watch","type":"\#(type)","target":{"space":"\#(space)"},"receivedAt":"2026-01-01T00:00:00.000Z","data":\#(data)}"#
        return Data((line + "\n").utf8)
    }
}

extension CotalRosterWireTests {
    @Test func warnsAboutDegradedMeshWithCurrentEmptyRoster() {
        var stream = CotalRosterStream(space: "main")
        stream.append(snapshot(agents: "[]"))
        let healthy = stream.roster
        stream.append(record("snapshot", #"{"filter":"roster","agents":[],"connection":{"connected":true,"warningReported":true}}"#))
        #expect(stream.roster != healthy)
        #expect(stream.roster.availability == .current)
    }
}
