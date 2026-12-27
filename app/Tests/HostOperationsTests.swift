import AppKit
import Testing
@testable import SheprdrCompanion

@Test func hostOperationsAcceptsOnlyUnambiguousUploadFolders() {
    for folder in ["~/Downloads", "~/reports/Q4-2026/", "/mnt/share/.incoming_01"] {
        #expect(HostOperations.isUploadDirectory(folder))
    }
    for folder in ["", "Downloads", "~/../private", "~someone/Downloads", "/tmp//test", "~/.",
                   "~/one\ntwo", "/tmp;echo", "~/$(pwd)", "~/target:file", "~/a*b", "-r", "~/x\0"] {
        #expect(!HostOperations.isUploadDirectory(folder))
    }
}

@Test func hostOperationsAcceptsOnlyIndividualWakeAddresses() {
    for address in ["02:00:aB:cd:ef:09", "00-a1-BC-d2-ef-01"] {
        #expect(HostOperations.isWakeMAC(address))
    }
    for address in ["", "ff:ff:ff:ff:ff:ff", "00:00:00:00:00:00", "01:00:5e:00:00:03",
                    "0:1:2:3:4:5", "00-aa:bb:cc:dd:ee", "+2:00:00:00:00:00",
                    "02:03:04:05:06:07\n", "02:03:04:05:06:07:invalid"] {
        #expect(!HostOperations.isWakeMAC(address))
    }
}

@Test func hostOperationsWakesOnlyAValidatedMACWithOneMagicPacket() async throws {
    let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: output) }
    let operations = HostOperations(sendWake: { try $0.write(to: output, options: .withoutOverwriting) })
    await #expect(throws: HostOperationError.invalidMAC) { try await operations.wake(mac: "00:01") }
    #expect(!FileManager.default.fileExists(atPath: output.path))
    try await operations.wake(mac: "02-aB-00-CD-09-ef")
    let bytes = try Data(contentsOf: output)
    let target: [UInt8] = [0x02, 0xab, 0x00, 0xcd, 0x09, 0xef]
    #expect(bytes == Data(repeating: 0xff, count: 6) + Data(Array(repeating: target, count: 16).joined()))
}

private struct HostFixture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var executable: URL { directory.appendingPathComponent("test command") }
    var record: URL { executable.appendingPathExtension("record") }

    init(_ script: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try Data(("#!/bin/sh\n" + script + "\n").utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}

@Test(arguments: [true, false], [true, false])
func diagnosticsReapHelpersBeforeQuitOrCancellationReturns(quit: Bool, ping: Bool) async throws {
    let expected = ping ? "-n -c 1 127.0.0.1" : "status --json"
    let fixture = try HostFixture("""
    [ "$*" = "\(expected)" ] || exit 2
    trap '' TERM
    /bin/sleep 20 &
    echo "$$ $!" > "$0.pids"
    /bin/mv "$0.pids" "$0.record"
    wait
    """)
    defer { fixture.remove() }
    let center = NotificationCenter()
    let task = Task {
        if ping { return await ConnectionProbe.ping(host: "127.0.0.1", executable: fixture.executable, notifications: center) }
        _ = try await DiscoveryTailnet.status(executable: fixture.executable, notifications: center)
        return true
    }
    defer { task.cancel() }
    for _ in 0..<150 where !FileManager.default.fileExists(atPath: fixture.record.path) {
        try await Task.sleep(for: .milliseconds(10))
    }
    let record = try String(contentsOf: fixture.record, encoding: .utf8)
    let pids = record.split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
    try #require(pids.count == 2 && pids.allSatisfy { $0 > 1 && getpgid($0) == pids[0] })
    defer { for pid in pids where getpgid(pid) == pids[0] { kill(pid, SIGKILL) } }
    if quit {
        center.post(name: NSApplication.willTerminateNotification, object: nil)
    } else {
        task.cancel()
    }
    #expect(kill(pids[0], 0) == -1 && errno == ESRCH)
    if ping {
        #expect(try await !task.value)
    } else {
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }
    for _ in 0..<50 where kill(pids[1], 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(kill(pids[1], 0) == -1 && errno == ESRCH)
}

@Test func diagnosticsTailnetHandlesMissingClientsAndTimesOutHungCommands() async throws {
    let fixture = try HostFixture("echo $$ > \"$0.record\"\nexec /bin/sleep 20")
    defer { fixture.remove() }
    let center = NotificationCenter()
    await #expect(throws: DiscoveryError.tailnetClientMissing) {
        _ = try await DiscoveryTailnet.status(executable: nil, notifications: center)
    }
    await #expect(throws: DiscoveryError.tailnetUnavailable) {
        _ = try await DiscoveryTailnet.status(executable: fixture.executable, notifications: center)
    }
    let pid = try #require(Int32(String(contentsOf: fixture.record, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
    #expect(pid > 1 && kill(pid, 0) == -1 && errno == ESRCH)
}

@Test func diagnosticsTailnetKeepsItsCLIEnvironmentAndLargerOutputBudgetPrivate() async throws {
    let fixture = try HostFixture(#"""
    if [ "$#" -eq 0 ]; then
        [ -z "$TAILSCALE_BE_CLI" ] && [ -z "$SHEPRDR_CONFIG" ] && [ "$PATH" = /usr/bin:/bin:/usr/sbin:/sbin ] || exit 2
        count=1
    else
        [ "$#" -eq 2 ] && [ "$1" = status ] && [ "$2" = --json ] && [ "$TAILSCALE_BE_CLI" = 1 ] || exit 3
        count=1024
    fi
    if [ -f "$0.record" ]; then printf x; fi
    exec /bin/dd if=/dev/zero bs=8192 count="$count"
    """#)
    defer { fixture.remove() }
    let center = NotificationCenter()
    let status = try await DiscoveryTailnet.status(executable: fixture.executable, notifications: center)
    #expect(status.count == 8 * 1024 * 1024)
    let ordinary = try await HostCommand.run(fixture.executable, arguments: [], timeout: .seconds(5))
    #expect(ordinary.count == 8192)
    try Data().write(to: fixture.record)
    await #expect(throws: DiscoveryError.tailnetUnavailable) {
        _ = try await DiscoveryTailnet.status(executable: fixture.executable, notifications: center)
    }
    await #expect(throws: HostOperationError.commandFailed) {
        _ = try await HostCommand.run(fixture.executable, arguments: [], timeout: .seconds(5))
    }
}

@Test(arguments: [true, false])
func hostOperationsReapsTheWholeCommandGroupOnCancellationOrTimeout(cancel: Bool) async throws {
    let fixture = try HostFixture("""
    trap '' TERM
    /bin/sleep 20 &
    echo "$$ $!" > "$0.record"
    wait
    """)
    defer { fixture.remove() }
    let task = Task {
        try await HostCommand.run(fixture.executable, arguments: [], timeout: .seconds(cancel ? 10 : 1))
    }
    defer { task.cancel() }
    for _ in 0..<150 where !FileManager.default.fileExists(atPath: fixture.record.path) {
        try await Task.sleep(for: .milliseconds(10))
    }
    let pids = try String(contentsOf: fixture.record, encoding: .utf8).split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
    try #require(pids.count == 2 && pids.allSatisfy { $0 > 1 })
    defer { for pid in pids where getpgid(pid) == pids[0] { kill(pid, SIGKILL) } }
    try #require(pids.allSatisfy { getpgid($0) == pids[0] })
    if cancel {
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    } else {
        await #expect(throws: HostOperationError.timedOut) { _ = try await task.value }
    }
    for _ in 0..<50 where kill(pids[1], 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
    for pid in pids { #expect(kill(pid, 0) == -1 && errno == ESRCH) }
}

@Test func hostOperationsStopReapsAnActiveUploadBeforeReturningAndClosesCopies() async throws {
    let fixture = try HostFixture("""
    [ ! -f "$0.record" ] || { echo unexpected >> "$0.record"; exit 1; }
    [ "$2" = "-b" ] || exit 2
    echo "$3" > "$0.source"
    trap '' TERM
    /bin/sleep 20 &
    echo "$$ $!" > "$0.pids"
    /bin/mv "$0.pids" "$0.record"
    wait
    """)
    defer { fixture.remove() }
    let operations = HostOperations(ssh: fixture.executable, sftp: fixture.executable)
    let copy = operations
    let upload = Task {
        try await copy.upload(files: [fixture.executable], to: "test") { _, _ in Issue.record("Unexpected progress") }
    }
    defer { upload.cancel() }
    for _ in 0..<200 where !FileManager.default.fileExists(atPath: fixture.record.path) {
        try await Task.sleep(for: .milliseconds(10))
    }
    let record = try String(contentsOf: fixture.record, encoding: .utf8)
    let pids = record.split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
    try #require(pids.count == 2 && pids.allSatisfy { $0 > 1 && getpgid($0) == pids[0] })
    defer { for pid in pids where getpgid(pid) == pids[0] { kill(pid, SIGKILL) } }

    let source = try String(contentsOf: fixture.executable.appendingPathExtension("source"), encoding: .utf8)
    let folder = URL(fileURLWithPath: String(source.dropLast())).deletingLastPathComponent()
    try #require(FileManager.default.fileExists(atPath: folder.path))
    operations.stop()
    #expect(!FileManager.default.fileExists(atPath: folder.path))
    #expect(kill(pids[0], 0) == -1 && errno == ESRCH)
    // launchd reaps the killed grandchild soon after its parent is gone.
    for _ in 0..<100 where kill(pids[1], 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(kill(pids[1], 0) == -1 && errno == ESRCH)
    copy.stop()
    await #expect(throws: CancellationError.self) { try await upload.value }
    await #expect(throws: CancellationError.self) { try await copy.restart(.xrdp, target: "test") }
    #expect(try String(contentsOf: fixture.record, encoding: .utf8) == record)
}

@Test func hostOperationsRestartsOnlyTheSelectedServiceUsingTrustedBatchSSH() async throws {
    let fixture = try HostFixture(#"printf '%s\n' "$@" > "$0.record""#)
    defer { fixture.remove() }
    let operations = HostOperations(ssh: fixture.executable)
    await #expect(throws: HostOperationError.invalidTarget) {
        try await operations.restart(.xrdp, target: "-oProxyCommand=bad")
    }
    #expect(!FileManager.default.fileExists(atPath: fixture.record.path))
    for (service, command) in [(HostService.xrdp, "sudo -n systemctl restart xrdp"),
                               (.sunshine, "systemctl --user restart sunshine")] {
        try await operations.restart(service, target: "test@host")
        let saved = try String(contentsOf: fixture.record, encoding: .utf8)
        let arguments = saved.split(separator: "\n").map(String.init)
        #expect(Array(arguments.suffix(3)) == ["--", "test@host", command])
        #expect(arguments.contains("-T"))
        for option in ["BatchMode=yes", "StrictHostKeyChecking=yes", "ConnectTimeout=5", "ForwardAgent=no",
                       "ControlPath=none", "ClearAllForwardings=yes", "PermitLocalCommand=no"] {
            #expect(arguments.contains(option))
        }
    }
}

@Test(arguments: ["write", "posix-rename,rename"])
func hostOperationsPreservesExistingRemoteFileIfUploadFails(denied: String) async throws {
    let fixture = try HostFixture(#"""
    printf '%s\n' "$3" > "$0.record"
    cd "${0%/*}" || exit 2
    exec /usr/bin/sftp -F /dev/null -D "/usr/libexec/sftp-server -P \#(denied)" "$@"
    """#)
    defer { fixture.remove() }
    let destination = fixture.directory.appendingPathComponent("remote")
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
    let source = fixture.directory.appendingPathComponent("report")
    let existing = destination.appendingPathComponent(source.lastPathComponent)
    try Data("new".utf8).write(to: source)
    try Data("original".utf8).write(to: existing)
    let operations = HostOperations(sftp: fixture.executable)
    await #expect(throws: HostOperationError.uploadFailed) {
        try await operations.upload(files: [source], to: "test", directory: destination.path) { _, _ in
            Issue.record("A failed transfer cannot count as uploaded")
        }
    }
    #expect(try Data(contentsOf: existing) == Data("original".utf8))
    let remote = try FileManager.default.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil)
    try #require(remote.count == 2)
    let stage = try #require(remote.first { $0.lastPathComponent.hasPrefix(".sheprdr-") })
    #expect(stage.pathExtension == "part")
    #expect(try Data(contentsOf: stage) == (denied == "write" ? Data() : Data("new".utf8)))
    let mode = try FileManager.default.attributesOfItem(atPath: stage.path)[.posixPermissions] as? Int
    #expect(mode == 0o600)
    let batch = try String(contentsOf: fixture.record, encoding: .utf8)
    #expect(!FileManager.default.fileExists(atPath: URL(fileURLWithPath: String(batch.dropLast())).deletingLastPathComponent().path))
}

@MainActor
@Test func hostOperationsUploadsLiteralFilesInOrderAndReportsCompletedCounts() async throws {
    let fixture = try HostFixture(#"""
    printf '%s\n' "$@" >> "$0.record"
    [ "$2" = "-b" ] || exit 2
    folder="${3%/*}"
    [ "$(/usr/bin/stat -f '%Lp' "$folder")" = 700 ] || exit 3
    [ ! -L "$folder/data" ] && [ -x "$folder/data" ] || exit 4
    /bin/cat "$folder/data" >> "$0.bytes"
    cd "${0%/*}" || exit 5
    exec /usr/bin/sftp -F /dev/null -D /usr/libexec/sftp-server "$@"
    """#)
    defer { fixture.remove() }
    let remote = fixture.directory.appendingPathComponent("Downloads")
    try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: false)
    let names = ["-a b;$(echo test).txt", #"Résumé '24 "quote" \*?[ab] #.txt"#]
    let files = names.map { fixture.directory.appendingPathComponent($0) }
    for file in files {
        try Data(file.lastPathComponent.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        try Data("original".utf8).write(to: remote.appendingPathComponent(file.lastPathComponent))
    }
    // Exercise the copy fallback without requiring a second volume.
    try #require(chflags(files[1].path, UInt32(UF_NODUMP)) == 0)
    let operations = HostOperations(sftp: fixture.executable)
    var completed: [Int] = []
    try await operations.upload(files: files, to: "user@test") { done, total in
        #expect(total == files.count)
        completed.append(done)
    }
    #expect(completed == [1, 2])
    let saved = try String(contentsOf: fixture.record, encoding: .utf8)
    let arguments = saved.split(separator: "\n").map(String.init)
    let records = arguments.split(separator: "-q")
    try #require(records.count == files.count)
    #expect(try FileManager.default.contentsOfDirectory(atPath: remote.path).sorted() == names.sorted())
    let bytes = try String(contentsOf: fixture.executable.appendingPathExtension("bytes"), encoding: .utf8)
    #expect(bytes == files.map(\.lastPathComponent).joined())
    for (file, record) in zip(files, records) {
        #expect(record.contains("StrictHostKeyChecking=yes") && record.contains("BatchMode=yes"))
        #expect(record.contains("ControlPath=none") && record.contains("ForwardAgent=no"))
        #expect(Array(record.suffix(2)) == ["--", "user@test"])
        let batch = URL(fileURLWithPath: try #require(record.dropFirst().first))
        #expect(!FileManager.default.fileExists(atPath: batch.deletingLastPathComponent().path))
        let uploaded = remote.appendingPathComponent(file.lastPathComponent)
        #expect(try Data(contentsOf: uploaded) == Data(contentsOf: file))
        #expect(try FileManager.default.attributesOfItem(atPath: uploaded.path)[.posixPermissions] as? Int == 0o700)
    }
    let custom = fixture.directory.appendingPathComponent("custom")
    try FileManager.default.createDirectory(at: custom, withIntermediateDirectories: false)
    try await operations.upload(files: [files[0]], to: "test", directory: custom.path + "/") { _, _ in }
    #expect(try FileManager.default.contentsOfDirectory(atPath: custom.path) == [names[0]])
}

@MainActor
@Test(arguments: [true, false])
func hostOperationsRejectsReplacedFilesBeforeTheirTurn(symlink: Bool) async throws {
    let fixture = try HostFixture(#"""
    [ "$2" = "-b" ] || exit 2
    /bin/cat "${3%/*}/data" >> "$0.record"
    """#)
    defer { fixture.remove() }
    let first = fixture.directory.appendingPathComponent("first")
    let second = fixture.directory.appendingPathComponent("second")
    let replacement = fixture.directory.appendingPathComponent("replacement")
    try Data("first".utf8).write(to: first)
    try Data("second".utf8).write(to: second)
    try Data("private".utf8).write(to: replacement)
    let operations = HostOperations(sftp: fixture.executable)
    await #expect(throws: HostOperationError.invalidFiles) {
        try await operations.upload(files: [first, second], to: "test") { done, _ in
            guard done == 1 else { return }
            do {
                try FileManager.default.removeItem(at: second)
                if symlink {
                    try FileManager.default.createSymbolicLink(at: second, withDestinationURL: replacement)
                } else {
                    try FileManager.default.moveItem(at: replacement, to: second)
                }
            } catch { Issue.record(error) }
        }
    }
    #expect(try String(contentsOf: fixture.record, encoding: .utf8) == "first")
}

@Test(arguments: ["report.pdf", "REPORT.PDF"])
func hostOperationsRejectsDuplicateUploadNamesBeforeSendingAnyFiles(secondName: String) async throws {
    let fixture = try HostFixture(#"echo attempted >> "$0.record""#)
    defer { fixture.remove() }
    let other = fixture.directory.appendingPathComponent("other")
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
    let first = fixture.directory.appendingPathComponent("report.pdf")
    let second = other.appendingPathComponent(secondName)
    try Data("first".utf8).write(to: first)
    try Data("second".utf8).write(to: second)
    let operations = HostOperations(sftp: fixture.executable)
    await #expect(throws: HostOperationError.duplicateUploadName) {
        try await operations.upload(files: [first, second], to: "test") { _, _ in Issue.record("Unexpected progress") }
    }
    #expect(!FileManager.default.fileExists(atPath: fixture.record.path))
}

@Test func hostOperationsRejectsInvalidUploadsBeforeSendingAnyFiles() async throws {
    let fixture = try HostFixture(#"echo attempted > "$0.record""#)
    defer { fixture.remove() }
    let link = fixture.directory.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture.executable)
    let remote = try #require(URL(string: "https://example.invalid/upload"))
    let newline = fixture.directory.appendingPathComponent("name\nquit")
    try Data().write(to: newline)
    let operations = HostOperations(sftp: fixture.executable)
    for files in [[], [fixture.executable, fixture.directory], [link], [remote], [fixture.record], [newline]] {
        await #expect(throws: HostOperationError.self) {
            try await operations.upload(files: files, to: "test") { _, _ in }
        }
    }
    await #expect(throws: HostOperationError.invalidDirectory) {
        try await operations.upload(files: [fixture.executable], to: "test", directory: "~/../other") { _, _ in }
    }
    await #expect(throws: HostOperationError.invalidTarget) {
        try await operations.upload(files: [fixture.executable], to: "test:other") { _, _ in }
    }
    #expect(!FileManager.default.fileExists(atPath: fixture.record.path))
}

@MainActor
@Test func hostOperationsStopsAtFailedUploadWithoutRevealingProcessOutput() async throws {
    let fixture = try HostFixture("""
    echo attempt >> "$0.record"
    [ "$(/usr/bin/wc -l < "$0.record")" -eq 1 ] && exit 0
    echo 'private synthetic output'
    echo 'private synthetic error' >&2
    exit 1
    """)
    defer { fixture.remove() }
    let operations = HostOperations(sftp: fixture.executable)
    let files = ["first", "second", "third"].map { fixture.directory.appendingPathComponent($0) }
    for file in files { try Data("test".utf8).write(to: file) }
    var completed: [Int] = []
    do {
        try await operations.upload(files: files, to: "test") { done, _ in completed.append(done) }
        Issue.record("The second upload failed")
    } catch {
        #expect(error.localizedDescription.lowercased().contains("upload"))
        #expect(!error.localizedDescription.contains("private"))
    }
    #expect(completed == [1])
    #expect(try String(contentsOf: fixture.record, encoding: .utf8) == "attempt\nattempt\n")
}

@Test func hostOperationsUsesOneSSHCommandForCPUDeltaMemoryAndNVIDIA() async throws {
    let fixture = try HostFixture(#"""
    printf '%s\n' "$@" >> "$0.record"
    cat <<'SAMPLE'
    cpu  100 0 20 800 5 3 2 0 10 1
    cpu  120 0 26 860 15 5 4 0 20 3
    MemTotal:       8388608 kB
    MemAvailable:   3145728 kB
    44, 61, 1536, 16384
    SAMPLE
    """#)
    defer { fixture.remove() }
    let operations = HostOperations(ssh: fixture.executable)
    let metrics = try await operations.telemetry(target: "test")
    #expect(metrics.cpuPercent == 30)
    #expect(metrics.memoryUsedMiB == 5120)
    #expect(metrics.memoryTotalMiB == 8192)
    #expect(metrics.gpuPercent == 44)
    #expect(metrics.gpuTemperatureC == 61)
    #expect(metrics.vramUsedMiB == 1536)
    #expect(metrics.vramTotalMiB == 16384)
    let record = try String(contentsOf: fixture.record, encoding: .utf8)
    #expect(record.components(separatedBy: "\n--\ntest\n").count == 2)
    #expect(record.contains("BatchMode=yes"))
    #expect(record.contains("StrictHostKeyChecking=yes"))
    #expect(record.contains("ConnectTimeout=5"))
    #expect(record.components(separatedBy: "/proc/stat").count == 3)
    #expect(record.contains("/proc/meminfo"))
    #expect(record.contains("nvidia-smi --query-gpu=utilization.gpu,temperature.gpu,memory.used,memory.total --format=csv,noheader,nounits"))
}

@Test func hostOperationsKeepsAvailableMetricsIfGPUCountersAreMissing() throws {
    let sample = """
    cpu 1 2 3 4 5 6 7 8
    cpu 1 2 3 5 5 6 7 8
    MemTotal: 2048 kB
    MemAvailable: 1024 kB
    """
    let cpuOnly = try #require(HostTelemetry.parse(Data(sample.utf8)))
    #expect(cpuOnly.cpuPercent == 0 && cpuOnly.memoryUsedMiB == 1)
    #expect(cpuOnly.gpuPercent == nil && cpuOnly.gpuTemperatureC == nil)
    #expect(cpuOnly.vramUsedMiB == nil && cpuOnly.vramTotalMiB == nil)
    let noLoad = try #require(HostTelemetry.parse(Data((sample + "\nN/A, 51, 1024, 16384").utf8)))
    #expect(noLoad.gpuPercent == nil && noLoad.gpuTemperatureC == 51)
    #expect(noLoad.vramUsedMiB == 1024 && noLoad.vramTotalMiB == 16384)
    let noVRAM = try #require(HostTelemetry.parse(Data((sample + "\n16, 451, 4096, 0").utf8)))
    #expect(noVRAM.gpuPercent == 16 && noVRAM.gpuTemperatureC == nil)
    #expect(noVRAM.vramUsedMiB == nil && noVRAM.vramTotalMiB == nil)
}

@Test func hostOperationsHandsTerminalAPrivateSelfRemovingSSHCommand() async throws {
    let fixture = try HostFixture(#"""
    [ "$1" = -b ] && [ "$2" = com.apple.Terminal ] && [ "$#" = 3 ] || exit 2
    case "$3" in */Sheprdr-*.command) ;; *) exit 3 ;; esac
    /bin/sh -n "$3" || exit 4
    /usr/bin/stat -f '%Lp' "$3" > "$0.record"
    /bin/cat "$3" >> "$0.record"
    /bin/rm -f "$3"
    """#)
    defer { fixture.remove() }
    let operations = HostOperations(terminal: fixture.executable)
    await #expect(throws: HostOperationError.invalidTarget) {
        try await operations.openTerminal(target: "host';echo unexpected")
    }
    #expect(!FileManager.default.fileExists(atPath: fixture.record.path))
    try await operations.openTerminal(target: "guest@office-alias")
    let script = try String(contentsOf: fixture.record, encoding: .utf8)
    #expect(script.hasPrefix("700\n#!/bin/sh\n/bin/rm -f \"$0\"\nexec /usr/bin/ssh "))
    #expect(script.contains("StrictHostKeyChecking=ask"))
    #expect(script.hasSuffix(" -- 'guest@office-alias'\n"))
}

@Test func hostOperationsStopRemovesPendingTerminalFileAfterLauncherExit() async throws {
    let fixture = try HostFixture(#"""
    printf '%s\n' "$$" "$3" > "$0.launch"
    /bin/mv "$0.launch" "$0.record"
    """#)
    defer { fixture.remove() }
    let operations = HostOperations(terminal: fixture.executable)
    let launch = Task { try await operations.openTerminal(target: "guest@test") }
    defer { launch.cancel() }
    for _ in 0..<200 where !FileManager.default.fileExists(atPath: fixture.record.path) {
        try await Task.sleep(for: .milliseconds(10))
    }
    let record = try String(contentsOf: fixture.record, encoding: .utf8).split(separator: "\n")
    try #require(record.count == 2)
    let pid = try #require(Int32(record[0]))
    let path = String(record[1])
    for _ in 0..<200 where kill(pid, 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
    try #require(kill(pid, 0) == -1 && errno == ESRCH)
    try #require(FileManager.default.fileExists(atPath: path))

    operations.stop()
    #expect(!FileManager.default.fileExists(atPath: path))
    await #expect(throws: CancellationError.self) { try await launch.value }
    await #expect(throws: CancellationError.self) { try await operations.openTerminal(target: "guest@test") }
}
