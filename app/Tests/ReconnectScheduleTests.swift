#if canImport(CSheprdrRDP)
import Testing
@testable import SheprdrCompanion

struct ReconnectScheduleTests {
    @Test func retryDelayIsCappedAndOnlyAReadySessionResetsIt() {
        var schedule = ReconnectSchedule()
        let network = NativeDesktopStatus.failed("Network connection lost")
        for seconds in [2, 4, 8, 16, 30, 30, 30] {
            #expect(schedule.retry(after: network, transient: true) == seconds)
        }
        schedule.connected()
        #expect(schedule.retry(after: network, transient: true) == 2)
        for status in [NativeDesktopStatus.signInRequired, .needsCertificateTrust("pin"), .disconnected] {
            #expect(schedule.retry(after: status, transient: true) == nil)
        }
        #expect(schedule.retry(after: .failed("Certificate changed"), transient: false) == nil)
    }
}
#endif
