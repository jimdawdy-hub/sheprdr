import Foundation
import Testing
@testable import SheprdrCompanion

@Test func watchdogArmedIdleWaitsForAFrameAndThirtySecondsAfterTheLastDamage() {
    var watch = DesktopWatchdog()
    #expect(watch.mode == .off)
    watch.arm(.idle, now: 5)
    #expect(watch.observe(lastDamageTime: nil, visualFingerprint: nil, now: 50) == nil)
    #expect(watch.mode == .idle)
    #expect(watch.observe(lastDamageTime: 51, visualFingerprint: nil, now: 51) == nil)
    #expect(watch.observe(lastDamageTime: 51, visualFingerprint: nil, now: 80.999) == nil)
    #expect(watch.observe(lastDamageTime: 80, visualFingerprint: nil, now: 81) == nil)
    #expect(watch.observe(lastDamageTime: 80, visualFingerprint: nil, now: 109.999) == nil)
    #expect(watch.observe(lastDamageTime: 80, visualFingerprint: nil, now: 110) == .idle)
    #expect(watch.mode == .off)
    #expect(watch.observe(lastDamageTime: 80, visualFingerprint: nil, now: 140) == nil)
    watch.arm(.idle, now: 141)
    #expect(watch.observe(lastDamageTime: 80, visualFingerprint: nil, now: 170) == nil)
    #expect(watch.observe(lastDamageTime: 80, visualFingerprint: nil, now: 171) == .idle)
}

@Test func watchdogTracksActivityWhileDisarmedAndRejectsOlderDamageOnRearm() {
    var watch = DesktopWatchdog()
    #expect(watch.observe(lastDamageTime: 10, visualFingerprint: nil, now: 10) == nil)
    #expect(watch.activity(now: 39.99) == "Active")
    #expect(watch.activity(now: 40) == "Idle 30s")
    #expect(watch.activity(now: 139) == "Idle 2m")
    watch.arm(.change, now: 140)
    #expect(watch.observe(lastDamageTime: 100, visualFingerprint: nil, now: 141) == nil)
    #expect(watch.observe(lastDamageTime: 80, visualFingerprint: nil, now: 142) == nil)
    #expect(watch.observe(lastDamageTime: 143, visualFingerprint: nil, now: 143) == .change)
    #expect(watch.activity(now: 143) == "Active")
    #expect(watch.observe(lastDamageTime: 144, visualFingerprint: nil, now: 144) == nil)
    watch.arm(.change, now: 144)
    #expect(watch.observe(lastDamageTime: 145, visualFingerprint: nil, now: 145) == .change)
    watch.arm(.idle, now: 145)
    watch.arm(.off, now: 146)
    #expect(watch.observe(lastDamageTime: 145, visualFingerprint: nil, now: 190) == nil)
}

@Test func watchdogUsesPixelsForStreamingVideoAndFallsBackToDamageWhenHidden() {
    var watch = DesktopWatchdog()
    watch.arm(.idle, now: 0)
    for second in 1...30 {
        let now = TimeInterval(second)
        #expect(watch.observe(lastDamageTime: now, visualFingerprint: 16, now: now) == nil)
    }
    #expect(watch.observe(lastDamageTime: 31, visualFingerprint: 16, now: 31) == .idle)
    #expect(watch.activity(now: 31) == "Idle 30s")
    watch.arm(.change, now: 31)
    #expect(watch.observe(lastDamageTime: 32, visualFingerprint: 16, now: 32) == nil)
    #expect(watch.observe(lastDamageTime: 33, visualFingerprint: 17, now: 33) == .change)
    watch.arm(.change, now: 34)
    #expect(watch.observe(lastDamageTime: 33, visualFingerprint: nil, now: 34) == nil)
    #expect(watch.observe(lastDamageTime: 35, visualFingerprint: nil, now: 35) == .change)
    watch.arm(.change, now: 35)
    #expect(watch.observe(lastDamageTime: 36, visualFingerprint: 24, now: 36) == nil)
    #expect(watch.observe(lastDamageTime: 37, visualFingerprint: 25, now: 37) == .change)
}

@Test func watchdogPrimesEachNewGenerationAndNeverReportsTheInitialFrameAsAChange() {
    var first = DesktopWatchdog()
    first.arm(.change, now: 0)
    #expect(first.observe(lastDamageTime: 1, visualFingerprint: nil, now: 1) == nil)
    #expect(first.observe(lastDamageTime: 2, visualFingerprint: nil, now: 2) == .change)
    var second = DesktopWatchdog()
    second.arm(.change, now: 3)
    #expect(second.observe(lastDamageTime: nil, visualFingerprint: 101, now: 4) == nil)
    #expect(second.observe(lastDamageTime: nil, visualFingerprint: 101, now: 5) == nil)
    #expect(second.observe(lastDamageTime: nil, visualFingerprint: 102, now: 6) == .change)
    #expect(second.mode == .off)
}

@Test func watchdogDoesNotCountOneConcurrentFrameTwice() {
    var watch = DesktopWatchdog()
    watch.arm(.change, now: 50)
    // The decoder may advance between reading uptime and reading the damage timestamp.
    #expect(watch.observe(lastDamageTime: 51.001, visualFingerprint: nil, now: 51) == nil)
    #expect(watch.observe(lastDamageTime: 51.001, visualFingerprint: nil, now: 52) == nil)
    #expect(watch.observe(lastDamageTime: 53, visualFingerprint: nil, now: 53) == .change)
}

@Test func watchdogChangeArmUsesThePictureAtTheClick() {
    var watch = DesktopWatchdog()
    #expect(watch.observe(lastDamageTime: 10, visualFingerprint: 1, now: 10) == nil)
    // The display already shows picture 2 when the user arms between timer ticks.
    watch.arm(.change, now: 10.8, lastDamageTime: 10.7, visualFingerprint: 2)
    #expect(watch.observe(lastDamageTime: 11, visualFingerprint: 2, now: 11) == nil)
    #expect(watch.mode == .change)
    #expect(watch.observe(lastDamageTime: 12, visualFingerprint: 3, now: 12) == .change)
    #expect(watch.mode == .off)
}

@Test func watchdogChangeArmBeforeFirstTickDetectsTheFirstSubsequentFrame() {
    var stream = DesktopWatchdog()
    stream.arm(.change, now: 20, lastDamageTime: nil, visualFingerprint: 41)
    #expect(stream.observe(lastDamageTime: 21, visualFingerprint: 42, now: 21) == .change)

    var rdp = DesktopWatchdog()
    rdp.arm(.change, now: 30, lastDamageTime: 29.9, visualFingerprint: nil)
    #expect(rdp.observe(lastDamageTime: 30.5, visualFingerprint: nil, now: 31) == .change)
    #expect(rdp.observe(lastDamageTime: 32, visualFingerprint: nil, now: 32) == nil)
}

@Test func watchdogRearmingReplacesTheOldModeAndRefreshesVisualActivity() {
    var watch = DesktopWatchdog()
    #expect(watch.observe(lastDamageTime: 1, visualFingerprint: 1, now: 1) == nil)
    watch.arm(.change, now: 2)
    watch.arm(.idle, now: 40, lastDamageTime: 39.9, visualFingerprint: 2)
    #expect(watch.mode == .idle)
    #expect(watch.activity(now: 40) == "Active")
    #expect(watch.observe(lastDamageTime: 41, visualFingerprint: 2, now: 41) == nil)
    #expect(watch.observe(lastDamageTime: 70, visualFingerprint: 2, now: 70) == .idle)
}

@Test func watchdogClickDamageCannotBecomeALaterRDPAlert() {
    var watch = DesktopWatchdog()
    #expect(watch.observe(lastDamageTime: 2, visualFingerprint: nil, now: 2) == nil)
    // The transport supplied a timestamp just after the click's uptime sample.
    watch.arm(.change, now: 5, lastDamageTime: 5.001, visualFingerprint: nil)
    #expect(watch.observe(lastDamageTime: 5.001, visualFingerprint: nil, now: 6) == nil)
    #expect(watch.observe(lastDamageTime: 6.5, visualFingerprint: nil, now: 7) == .change)
}

@Test func watchdogCannotReuseAnOldPictureIfTheClickHasNoSample() {
    var watch = DesktopWatchdog()
    #expect(watch.observe(lastDamageTime: nil, visualFingerprint: 1, now: 1) == nil)
    watch.arm(.change, now: 5, lastDamageTime: nil, visualFingerprint: nil)
    #expect(watch.observe(lastDamageTime: nil, visualFingerprint: 2, now: 6) == nil)
    #expect(watch.observe(lastDamageTime: nil, visualFingerprint: 3, now: 7) == .change)
}
