#if canImport(CSheprdrMoonlight)
import CSheprdrMoonlight
import Darwin
import Testing
@testable import SheprdrCompanion

@Test @MainActor func moonlightRetriesOnlyFailedNetworkAndVideoTransportErrors() {
    var status = SheprdrMoonlightStatus()
    for code in [-100, -101, ETIMEDOUT, ECONNREFUSED, EHOSTUNREACH, ENETUNREACH, ECONNRESET, EPIPE] {
        status.error_code = code
        for phase in [SHEPRDR_MOONLIGHT_CONNECTING, SHEPRDR_MOONLIGHT_READY, SHEPRDR_MOONLIGHT_STOPPED] {
            status.phase = phase
            #expect(!MoonlightDesktopSession.isTransient(status))
        }
        status.phase = SHEPRDR_MOONLIGHT_FAILED
        #expect(MoonlightDesktopSession.isTransient(status))
    }
    for code in [0, -1, -102, -103, -104, EACCES, EINVAL] {
        status.error_code = code
        #expect(!MoonlightDesktopSession.isTransient(status))
    }
}
#endif
