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
