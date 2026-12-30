#if canImport(CSheprdrRDP)
import Darwin
import Foundation
import Testing
@testable import SheprdrCompanion

@MainActor
struct NativeClipboardChildTests {
    private struct Fixture {
        let helper = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var log: URL { helper.appendingPathExtension("pids") }

        init(_ script: String) throws {
            try Data(("#!/bin/sh\n" + script + "\n").utf8).write(to: helper)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        }

        func remove() {
            try? FileManager.default.removeItem(at: helper)
            try? FileManager.default.removeItem(at: log)
        }

        func processes(line: Int = 0) async throws -> [pid_t] {
            for _ in 0..<200 {
                let records = (try? String(contentsOf: log, encoding: .utf8))?.split(separator: "\n") ?? []
                if records.indices.contains(line) {
                    let ids = records[line].split(separator: " ").compactMap { pid_t($0) }
                    if ids.count == 2 && ids.allSatisfy({ $0 > 1 }) { return ids }
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw CocoaError(.fileReadUnknown)
        }

        @MainActor
        func controller(_ status: @escaping (ClipboardHelperStatus) -> Void) throws -> NativeClipboardController {
            let text = WorkspaceSettingsStore.starter + """

            [[tiles]]
            id = "peer"
            kind = "moonlight"
            host = "guest.invalid"
            label = "Guest"
            width = 1280
            height = 800
            app = "Desktop"
            fps = 30
            codec = "h264"
            ssh_target = "test-peer"
            """
            let config = try WorkspaceConfig.load(Data(text.utf8))
            return try #require(NativeClipboardController(config: config, profiles: config.tiles,
                                                          executable: helper, onStatus: status))
        }
    }

    @Test func pushIgnoresAnEarlierCopyAndWaitsForItsOwnResult() async throws {
        let fixture = try Fixture(#"""
        IFS= read -r command || exit 3
        echo '{"target":"peer","state":"sent","revision":41}'
        # Separate the two replies so accepting the stale one can fail the test.
        /bin/sleep 0.3
        : > "$0.pids"
        echo '{"target":"peer","state":"sent","revision":42}'
        IFS= read -r command
        """#)
        defer { fixture.remove() }
        var replies: [Int] = []
        let controller = try fixture.controller { status in
            if let revision = status.revision { replies.append(revision) }
        }
        controller.start()
        defer { controller.stop() }
        try await controller.push(to: "peer", revision: 42, timeout: .seconds(20))
        #expect(replies == [41, 42])
        #expect(FileManager.default.fileExists(atPath: fixture.log.path))
    }

    @Test(arguments: [
        ("echo '{\"target\":\"peer\",\"state\":\"send_failed\",\"revision\":42}'; exec /bin/sleep 10", GuestPasteError.notDelivered),
        ("echo '{\"target\":\"peer\",\"state\":\"no_text\",\"revision\":42}'; exec /bin/sleep 10", .noText),
        ("exit 1", .notDelivered)
    ])
    func pushReportsWhyTheTextDidNotArrive(reply: String, expected: GuestPasteError) async throws {
        let fixture = try Fixture("IFS= read -r command || exit 3\n" + reply)
        defer { fixture.remove() }
        let controller = try fixture.controller { _ in }
        controller.start()
        defer { controller.stop() }
        await #expect(throws: expected) { try await controller.push(to: "peer", revision: 42) }
    }

    @Test func explicitPushSendsOnlyTheTargetAndClickRevision() async throws {
        let fixture = try Fixture(#"""
        IFS= read -r command || exit 3
        printf '%s\n' "$command" > "$0.pids"
        echo '{"target":"peer","state":"sent"}'
        exec /bin/sleep 10
        """#)
        defer { fixture.remove() }
        var states: [String] = []
        let controller = try fixture.controller { states.append($0.state) }
        controller.start()
        defer { controller.stop() }
        controller.sendCurrent(to: "peer", revision: 42)
        for _ in 0..<100 where states.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        let command = try JSONSerialization.jsonObject(with: Data(contentsOf: fixture.log)) as? NSDictionary
        #expect(command == ["kind": "send_at", "target": "peer", "revision": 42])
    }

    @Test(arguments: [true, false])
    func stoppingOrReleasingReapsAStubbornHelperAndItsPrivateSSHChild(explicitStop: Bool) async throws {
        let fixture = try Fixture("""
        trap '' TERM
        /bin/sleep 15 </dev/null >/dev/null 2>&1 &
        echo "$$ $!" > "$0.pids"
        wait
        """)
        defer { fixture.remove() }
        var statuses: [ClipboardHelperStatus] = []
        var controller: NativeClipboardController? = try fixture.controller { statuses.append($0) }
        controller?.start()
        defer { controller?.stop() }
        let ids = try await fixture.processes()
        try #require(ids.allSatisfy { getpgid($0) == ids[0] })
        defer { for pid in ids.reversed() where getpgid(pid) == ids[0] { kill(pid, SIGKILL) } }
        let start = ContinuousClock.now
        if explicitStop { controller?.stop() } else { controller = nil }
        #expect(start.duration(to: .now) < .seconds(1))
        for _ in 0..<50 where ids.contains(where: { kill($0, 0) == 0 }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        for pid in ids { #expect(kill(pid, 0) == -1 && errno == ESRCH) }
        #expect(statuses.isEmpty)
    }

    @Test func wrapperDeathReapsItsPipeHolderAndRestartsWithFocus() async throws {
        let fixture = try Fixture(#"""
        trap '' TERM
        /bin/sleep 15 </dev/null &
        [ -f "$0.pids" ] && retry=1
        echo "$$ $!" >> "$0.pids"
        IFS= read -r command || exit 3
        [ "$retry" = 1 ] || exit 23
        case "$command" in *'"focus"'*) ;; *) exit 4 ;; esac
        case "$command" in *'"peer"'*) ;; *) exit 5 ;; esac
        echo '{"target":"peer","state":"connected"}'
        wait
        """#)
        defer { fixture.remove() }
        var states: [String] = []
        let controller = try fixture.controller { states.append($0.state) }
        controller.setFocus("peer")
        controller.start()
        defer { controller.stop() }
        let first = try await fixture.processes()
        for _ in 0..<150 where !states.contains("connected") { try await Task.sleep(for: .milliseconds(20)) }
        try #require(states == ["helper_unavailable", "connected"])
        let second = try await fixture.processes(line: 1)
        for pid in first { #expect(kill(pid, 0) == -1 && errno == ESRCH) }
        #expect(second.allSatisfy { getpgid($0) == second[0] })
        controller.stop()
        for _ in 0..<50 where second.contains(where: { kill($0, 0) == 0 }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        for pid in second { #expect(kill(pid, 0) == -1 && errno == ESRCH) }
    }

    @Test func immediateRestartFromAnUnavailableCallbackDoesNotScheduleASecondHelper() async throws {
        let fixture = try Fixture(#"""
        [ -f "$0.pids" ] && retry=1
        echo "$$ $$" >> "$0.pids"
        [ "$retry" = 1 ] || exit 23
        echo '{"target":"peer","state":"connected"}'
        exec /bin/sleep 10
        """#)
        defer { fixture.remove() }
        var states: [String] = []
        weak var active: NativeClipboardController?
        let controller = try fixture.controller { status in
            states.append(status.state)
            if status.state == "helper_unavailable" {
                active?.stop()
                active?.start()
            }
        }
        active = controller
        controller.start()
        defer { controller.stop() }
        let replacement = try await fixture.processes(line: 1)[0]
        defer {
            controller.stop()
            var info = siginfo_t()
            if getpgid(replacement) == replacement,
               waitid(P_PID, id_t(replacement), &info, WNOHANG | WNOWAIT | WEXITED) == 0 {
                kill(replacement, SIGKILL)
                waitpid(replacement, nil, 0)
            }
        }
        try await Task.sleep(for: .milliseconds(1500))
        #expect(states == ["helper_unavailable", "connected"])
        #expect(try String(contentsOf: fixture.log, encoding: .utf8).split(separator: "\n").count == 2)
        controller.stop()
        #expect(kill(replacement, 0) == -1 && errno == ESRCH)
    }

    @Test func stoppingFromAStatusCallbackDiscardsBufferedUpdatesFromThatHelper() async throws {
        let fixture = try Fixture(#"""
        printf '{"target":"peer","state":"connected"}\n{"target":"peer","state":"stale"}\n'
        exec /bin/sleep 10
        """#)
        defer { fixture.remove() }
        weak var active: NativeClipboardController?
        var states: [String] = []
        let controller = try fixture.controller { status in
            states.append(status.state)
            active?.stop()
        }
        active = controller
        controller.start()
        defer { controller.stop() }
        for _ in 0..<100 where states.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(states == ["connected"])
    }
}
#endif
