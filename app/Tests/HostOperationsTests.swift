import Foundation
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
