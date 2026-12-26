import Darwin
import Foundation
import Testing
@testable import SheprdrCompanion

@MainActor
struct CotalChildTests {
    private func observer(_ body: String) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data(("#!/bin/sh\n" + body + "\n").utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        return file
    }

    @Test func stoppingAWatchReapsEvenAChildThatIgnoresTermination() async throws {
        let file = try observer("""
        trap '' TERM
        echo $$
        exec /bin/sleep 12
        """)
        defer { try? FileManager.default.removeItem(at: file) }
        var output = Data()
        var unavailable = 0
        let watch = CotalWatch(executable: file, space: "main", onOutput: { output.append($0) },
                               onUnavailable: { unavailable += 1 })
        watch.start()
        defer { watch.stop() }
        for _ in 0..<150 where !output.contains(10) { try await Task.sleep(for: .milliseconds(20)) }
        let pid = try #require(Int32(String(decoding: output, as: UTF8.self).trimmingCharacters(in: .newlines)))
        try #require(pid > 1 && kill(pid, 0) == 0)
        defer { if kill(pid, 0) == 0 { kill(pid, SIGKILL) } }
        let started = ContinuousClock.now
        watch.stop()
        #expect(started.duration(to: .now) < .seconds(1))
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
        #expect(unavailable == 0)
    }

    @Test(arguments: ["wait", "trap - TERM; wait", "exit 0", "/bin/sleep 0.15"])
    func stoppingAnExecutableWrapperAlsoStopsItsPrivateWatcher(wrapper: String) async throws {
        let file = try observer("""
        trap '' TERM
        /bin/sleep 12 &
        echo $$ $!
        \(wrapper)
        """)
        defer { try? FileManager.default.removeItem(at: file) }
        var output = Data()
        var unavailable = false
        let watch = CotalWatch(executable: file, space: "main", onOutput: { output.append($0) },
                               onUnavailable: { unavailable = true })
        watch.start()
        defer { watch.stop() }
        for _ in 0..<150 where !output.contains(10) { try await Task.sleep(for: .milliseconds(20)) }
        let pids = String(decoding: output, as: UTF8.self).split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
        try #require(pids.count == 2 && pids.allSatisfy { $0 > 1 })
        defer { for pid in pids where getpgid(pid) == pids[0] { kill(pid, SIGKILL) } }
        if !wrapper.contains("wait") {
            for _ in 0..<100 where kill(pids[0], 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
            try #require(getpgid(pids[0]) == -1 && errno == ESRCH)
        }
        try #require(getpgid(pids[1]) == pids[0])
        watch.stop()
        for _ in 0..<40 where kill(pids[1], 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(kill(pids[1], 0) == -1 && errno == ESRCH)
        #expect(!unavailable)
    }

    @Test(arguments: ["/bin/sleep 12 </dev/null >/dev/null 2>&1 &", """
        (while kill -0 $$ 2>/dev/null; do /bin/sleep 0.02; done
         exec /bin/sleep 12 </dev/null >/dev/null 2>&1) &
        """])
    func wrapperExitReapsAWatcherWithRedirectedOutputBeforeRetry(child: String) async throws {
        let file = try observer("""
        trap '' TERM
        \(child)
        echo $$ $!
        exit 23
        """)
        defer { try? FileManager.default.removeItem(at: file) }
        var output = Data()
        var unavailable = false
        let watch = CotalWatch(executable: file, space: "main", onOutput: { output.append($0) },
                               onUnavailable: { unavailable = true })
        watch.start()
        defer { watch.stop() }
        for _ in 0..<150 where !unavailable { try await Task.sleep(for: .milliseconds(20)) }
        let pids = String(decoding: output, as: UTF8.self).split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
        try #require(pids.count == 2 && pids.allSatisfy { $0 > 1 })
        defer { for pid in pids where getpgid(pid) == pids[0] { kill(pid, SIGKILL) } }
        #expect(watch.lastIssue == .watchExited(23))
        for _ in 0..<40 where kill(pids[1], 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        for pid in pids { #expect(kill(pid, 0) == -1 && errno == ESRCH) }
    }

    @Test func exitingWriterLeavesNoRedirectedWorkerBeforeRetryOrAfterStop() async throws {
        let file = try observer("""
        trap '' TERM
        (while kill -0 $$ 2>/dev/null; do /bin/sleep 0.02; done
         /bin/sleep 12 </dev/null >/dev/null 2>&1 &
         echo $$ $!
         exit 0) &
        exit 23
        """)
        defer { try? FileManager.default.removeItem(at: file) }
        var output = Data()
        var unavailable = false
        let watch = CotalWatch(executable: file, space: "main", onOutput: { output.append($0) },
                               onUnavailable: { unavailable = true })
        watch.start()
        defer { watch.stop() }
        for _ in 0..<150 where !unavailable { try await Task.sleep(for: .milliseconds(20)) }
        try #require(unavailable && watch.lastIssue == .watchExited(23))
        let pids = String(decoding: output, as: UTF8.self).split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
        try #require(pids.count == 2 && pids.allSatisfy { $0 > 1 })
        let worker = pids[1]
        defer { if getpgid(worker) == pids[0] { kill(worker, SIGKILL) } }
        for _ in 0..<40 where kill(-pids[0], 0) != -1 || errno != ESRCH { try await Task.sleep(for: .milliseconds(10)) }
        #expect(kill(worker, 0) == -1 && errno == ESRCH)
        #expect(kill(-pids[0], 0) == -1 && errno == ESRCH)
        watch.stop()
        #expect(kill(worker, 0) == -1 && errno == ESRCH)
    }

    @Test(arguments: [true, false])
    func stoppingOrReleasingReapsARedirectedChildEvenIfTheWrapperAcceptsTERM(stop: Bool) async throws {
        let file = try observer("""
        trap '' TERM
        /bin/sleep 12 </dev/null >/dev/null 2>&1 &
        trap - TERM
        echo $$ $!
        wait
        """)
        defer { try? FileManager.default.removeItem(at: file) }
        var output = Data()
        var watch: CotalWatch? = CotalWatch(executable: file, space: "main", onOutput: { output.append($0) },
                                            onUnavailable: { Issue.record("Unexpected watcher failure") })
        watch?.start()
        defer { watch?.stop() }
        for _ in 0..<150 where !output.contains(10) { try await Task.sleep(for: .milliseconds(20)) }
        let pids = String(decoding: output, as: UTF8.self).split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
        try #require(pids.count == 2 && pids.allSatisfy { $0 > 1 && getpgid($0) == pids[0] })
        defer {
            for pid in pids.reversed() where getpgid(pid) == pids[0] { kill(pid, SIGKILL) }
            while waitpid(pids[0], nil, 0) < 0 && errno == EINTR {}
        }
        if stop { watch?.stop() } else { watch = nil }
        for _ in 0..<40 where kill(pids[1], 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        for pid in pids { #expect(kill(pid, 0) == -1 && errno == ESRCH) }
    }

    @Test func restartingDuringAnUnavailableCallbackKeepsTheReplacementOwned() async throws {
        let file = try observer("""
        if [ ! -f "$0.ready" ]; then : > "$0.ready"; exit 23; fi
        echo $$
        exec /bin/sleep 12
        """)
        defer {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: file.appendingPathExtension("ready"))
        }
        var output = Data()
        weak var active: CotalWatch?
        let watch = CotalWatch(executable: file, space: "main", onOutput: { output.append($0) }, onUnavailable: {
            active?.stop()
            active?.start()
        })
        active = watch
        watch.start()
        defer { watch.stop() }
        for _ in 0..<150 where !output.contains(10) { try await Task.sleep(for: .milliseconds(20)) }
        let pid = try #require(Int32(String(decoding: output, as: UTF8.self).trimmingCharacters(in: .newlines)))
        defer {
            var info = siginfo_t()
            if pid > 1, getpgid(pid) == pid, waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0 {
                kill(pid, SIGKILL)
                waitpid(pid, nil, 0)
            }
        }
        try await Task.sleep(for: .milliseconds(1500))
        watch.stop()
        #expect(String(decoding: output, as: UTF8.self) == "\(pid)\n")
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
    }

    @Test(arguments: ["exit 23", "exec 1>&-\n/bin/sleep 0.02\nexit 23"])
    func realExitAndMissingExecutableReachTheRosterAsDistinctFailures(script: String) async throws {
        let file = try observer(script)
        defer { try? FileManager.default.removeItem(at: file) }
        let missing = file.appendingPathExtension("missing")
        for (path, expected) in [(file, CotalRoster.Issue.watchExited(23)), (missing, .launchFailed)] {
            var stream = CotalRosterStream(space: "main")
            weak var active: CotalWatch?
            let watch = CotalWatch(executable: path, space: "main", onOutput: { stream.append($0) },
                                   onUnavailable: { stream.disconnected(active?.lastIssue) })
            active = watch
            watch.start()
            defer { watch.stop() }
            for _ in 0..<150 where stream.roster.connected == nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(stream.roster.health == .disconnected)
            #expect(stream.roster.issue == expected)
        }
    }
}
