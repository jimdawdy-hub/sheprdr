import Darwin
import Foundation
import Testing
@testable import SheprdrCompanion

@MainActor
struct CotalWatchTests {
    @Test func launchesWatchWithSeparateArgumentsAndStreamsOutput() async throws {
        let (directory, executable) = try makeObserver(#"""
        #!/bin/sh
        printf '%s\n' "$@"
        """#)
        defer { try? FileManager.default.removeItem(at: directory) }

        var received = Data()
        let watch = CotalWatch(executable: executable, space: "main", onOutput: { received.append($0) },
                               onUnavailable: {})
        defer { watch.stop() }
        watch.start()

        let expected = "watch\n--space\nmain\n--view\nroster\n--json\n"
        #expect(await waitUntil { received.count >= expected.utf8.count })
        #expect(String(decoding: received, as: UTF8.self) == expected)
    }

    @Test func signalsExitAndStartsAnotherChild() async throws {
        let (directory, executable) = try makeObserver("#!/bin/sh\nprintf 'ready\\n'")
        defer { try? FileManager.default.removeItem(at: directory) }

        var received = Data()
        var unavailableCount = 0
        let watch = CotalWatch(executable: executable, space: "main", onOutput: { received.append($0) },
                               onUnavailable: { unavailableCount += 1 })
        defer { watch.stop() }
        watch.start()

        #expect(await waitUntil { received.count >= "ready\nready\n".utf8.count })
        #expect(String(decoding: received, as: UTF8.self).hasPrefix("ready\nready\n"))
        #expect(unavailableCount >= 1)
    }

    @Test func stopTerminatesTheOwnedChild() async throws {
        let (directory, executable) = try makeObserver(#"""
        #!/bin/sh
        printf '%s\n' "$$"
        exec /bin/sleep 30
        """#)
        defer { try? FileManager.default.removeItem(at: directory) }

        var received = Data()
        var unavailableCount = 0
        let watch = CotalWatch(executable: executable, space: "main", onOutput: { received.append($0) },
                               onUnavailable: { unavailableCount += 1 })
        defer { watch.stop() }
        watch.start()

        let started = await waitUntil { received.contains(10) }
        try #require(started)
        let pidText = String(decoding: received, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let pid = try #require(Int32(pidText))
        try #require(pid > 0 && kill(pid, 0) == 0)
        watch.stop()
        #expect(await waitUntil { kill(pid, 0) == -1 && errno == ESRCH })
        #expect(unavailableCount == 0)
    }

    @Test func rosterBecomesStaleThenRecoversAfterExit() async throws {
        let first = rosterRecord(agentID: "synthetic-a")
        let replacement = rosterRecord(agentID: "synthetic-b")
        let (directory, executable) = try makeObserver("""
        #!/bin/sh
        if [ -f "$0.seen" ]; then
          printf '%s\\n' '\(replacement)'
          exec /bin/sleep 30
        fi
        : > "$0.seen"
        printf '%s\\n' '\(first)'
        """)
        defer { try? FileManager.default.removeItem(at: directory) }

        var stream = CotalRosterStream(space: "main")
        var states: [CotalRoster] = []
        let watch = CotalWatch(executable: executable, space: "main", onOutput: { bytes in
            stream.append(bytes)
            states.append(stream.roster)
        }, onUnavailable: {
            stream.disconnected()
            states.append(stream.roster)
        })
        defer { watch.stop() }
        watch.start()

        #expect(await waitUntil { stream.roster.agents.map(\.id) == ["synthetic-b"] })
        let sawCurrent = states.contains { $0.availability == .current && $0.agents.map(\.id) == ["synthetic-a"] }
        let sawStale = states.contains { $0.availability == .stale && $0.agents.map(\.id) == ["synthetic-a"] }
        #expect(sawCurrent)
        #expect(sawStale)
        #expect(stream.roster.availability == .current)
    }

    private func rosterRecord(agentID: String) -> String {
        #"{"schemaVersion":1,"stream":"watch","type":"snapshot","target":{"space":"main"},"receivedAt":"2026-01-01T00:00:00.000Z","data":{"kind":"observation-metadata","filter":"roster","agents":[{"id":"\#(agentID)","name":"codex","role":null,"kind":"agent","reportedStatus":"idle","activity":null,"heartbeatAt":"2026-01-01T00:00:00.000Z"}],"connection":{"connected":true,"errorReported":false,"warningReported":false}}}"#
    }

    private func makeObserver(_ script: String) throws -> (URL, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let executable = directory.appendingPathComponent("test-observer")
        try (script + "\n").write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        return (directory, executable)
    }

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        // Other AppKit tests can occupy the main actor before the watcher gets its first callback.
        for _ in 0..<200 {
            if condition() { return true }
            do { try await Task.sleep(for: .milliseconds(20)) }
            catch { return false }
        }
        return condition()
    }
}
