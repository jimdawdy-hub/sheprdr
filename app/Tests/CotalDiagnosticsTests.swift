import Foundation
import Testing
@testable import SheprdrCompanion

struct CotalDiagnosticsTests {
    private func record(_ type: String, data: String, schema: Int = 1) -> Data {
        let text = #"{"schemaVersion":\#(schema),"stream":"watch","type":"\#(type)","target":{"space":"main"},"receivedAt":"2026-01-01T00:00:00.123Z","data":\#(data)}"#
        return Data((text + "\n").utf8)
    }

    private var snapshot: Data {
        record("snapshot", data: #"{"filter":"roster","agents":[],"connection":{"connected":true}}"#)
    }

    @Test func firstInvalidRecordReportsDegradedInsteadOfWaitingForAConnection() {
        var stream = CotalRosterStream(space: "main")
        stream.append(Data("malformed record\n".utf8))
        #expect(stream.roster.health == .degraded)
        stream.append(snapshot)
        #expect(stream.roster.health == .healthy)
    }

    @Test func connectionWarningsDoNotInvalidateACurrentRoster() {
        var stream = CotalRosterStream(space: "main")
        stream.append(snapshot)
        let timestamp = stream.roster.lastSnapshotAt
        stream.append(record("connection", data: #"{"connected":true,"warningReported":true}"#))
        #expect(stream.roster.health == .degraded)
        #expect(stream.roster.warningReported)
        #expect(stream.roster.availability == .current)
        #expect(stream.roster.lastSnapshotAt == timestamp)
        stream.append(record("connection", data: #"{"connected":true,"warningReported":false}"#))
        #expect(stream.roster.health == .healthy)
    }

    @Test func cleanObserverExitPreservesTheReportedCause() {
        var stream = CotalRosterStream(space: "main")
        stream.append(snapshot)
        stream.append(record("error", data: "{}"))
        stream.disconnected(.watchExited(0))
        #expect(stream.roster.health == .disconnected)
        #expect(stream.roster.issue == .observerError)
    }

    @Test func staleRecordsKeepTheLastSuccessfulSnapshotAndExplainTheirCause() throws {
        let failures: [(Data, CotalRoster.Issue)] = [
            (Data("invalid\n".utf8), .malformedRecord),
            (record("snapshot", data: "{}", schema: 7), .unsupportedSchema(7)),
            (Data(repeating: 0x78, count: 401) + Data([10]), .oversizedRecord(400)),
            (record("snapshot", data: #"{"filter":"roster","connection":{"connected":true}}"#), .malformedRecord),
            (record("gap", data: #"{"reason":"Observer connection changed; hidden detail"}"#), .observerGap),
            (record("connection", data: #"{"connected":false}"#), .connectionLost),
            (record("connection", data: #"{"connected":true,"errorReported":true}"#), .connectionError),
            (record("error", data: "{}"), .observerError),
            (record("end", data: "{}"), .observerEnded)
        ]
        for (input, expected) in failures {
            var stream = CotalRosterStream(space: "main", maximumRecordBytes: 400)
            stream.append(snapshot)
            let received = try #require(stream.roster.lastSnapshotAt)
            #expect(abs(received.timeIntervalSince1970 - 1_767_225_600.123) < 0.001)
            stream.append(input)
            #expect(stream.roster.issue == expected)
            #expect(stream.roster.lastSnapshotAt == received)
            #expect(stream.roster.availability == .stale)
            stream.append(snapshot)
            #expect(stream.roster.issue == nil)
            #expect(stream.roster.health == .healthy)
        }
    }
}
