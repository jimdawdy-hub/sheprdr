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
