#if canImport(CSheprdrRDP)
import Foundation
import Testing
@testable import SheprdrCompanion

@Test @MainActor func rdpFailuresExplainLikelyCausesWithoutRawProtocolCodes() {
    let expected: [(UInt32, String)] = [
        (0x00020005, "host name"),
        (0x00020006, "port"),
        (0x00020008, "TLS"),
        (0x0002000D, "network"),
        (0x0002001C, "timed out"),
        (0x00010001, "server"),
        (0x00020018, "locked"),
        (0x00020012, "disabled"),
        (0xFFFF_FFFF, "Connection Doctor")
    ]
    for (code, requiredText) in expected {
        guard case let .failed(message) = RDPDesktopSession.connectionFailure(code) else {
            Issue.record("No diagnostic for error \(code)")
            continue
        }
        #expect(message.localizedCaseInsensitiveContains(requiredText))
        #expect(!message.contains("0x"))
    }
    for code: UInt32 in [0x00020009, 0x00020014, 0x00020015, 0x0002001B, 0x0001000A] {
        #expect(RDPDesktopSession.connectionFailure(code) == .signInRequired)
    }
}

@Test @MainActor func rdpRetriesOnlyTransientFailuresAndNeverCredentialOrTrustFailures() {
    for code: UInt32 in [0x00020004, 0x00020005, 0x00020006, 0x0002000D, 0x0002001C, 0x0002001D] {
        #expect(RDPDesktopSession.isTransient(code))
    }
    for code: UInt32 in [0, 0x00010002, 0x0001000A, 0x00020008, 0x00020009, 0x0002000C, 0xFFFF_FFFF] {
        #expect(!RDPDesktopSession.isTransient(code))
    }
    for code in UInt32(0x0002000E)...0x0002001B {
        #expect(!RDPDesktopSession.isTransient(code))
    }
}
#endif

#if canImport(CSheprdrMoonlight)
@Test @MainActor func moonlightFailuresExplainStreamAndNetworkProblems() {
    #expect(MoonlightDesktopSession.connectionFailure(0) == .disconnected)
    let expected: [(Int32, String)] = [
        (-100, "47998"),
        (-101, "bitrate"),
        (-102, "capture"),
        (-103, "protected"),
        (-104, "resolution"),
        (ETIMEDOUT, "timed out"),
        (ECONNREFUSED, "refused"),
        (EHOSTUNREACH, "unreachable"),
        (ENETUNREACH, "unreachable"),
        (-67890, "Connection Doctor")
    ]
    for (code, requiredText) in expected {
        guard case let .failed(message) = MoonlightDesktopSession.connectionFailure(code) else {
            Issue.record("No diagnostic for error \(code)")
            continue
        }
        #expect(message.localizedCaseInsensitiveContains(requiredText))
    }
}
#endif
