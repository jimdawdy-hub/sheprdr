#if canImport(CSheprdrMoonlight)
import CSheprdrMoonlight
import Testing
@testable import SheprdrCompanion

@Test func moonlightFrameActivityUsesUptimeSecondsAndPreservesWideRevisions() {
    var sample = SheprdrMoonlightStatus()
    #expect(sample.frameRevision == 0)
    #expect(sample.lastDamageTime == nil)
    sample.frame_revision = UInt64(UInt32.max) + 1
    sample.last_damage_ns = 1_234_500_000_000
    #expect(sample.frameRevision == 4_294_967_296)
    #expect(sample.lastDamageTime == 1234.5)
}
#endif
