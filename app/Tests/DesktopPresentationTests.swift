import CoreGraphics
import Foundation
import Testing
@testable import SheprdrCompanion

private extension DesktopPresentation {
    mutating func tick(_ revision: UInt64, at now: TimeInterval, visible: Bool = true,
                       thumbnail: Bool = false, streaming: Bool = false) -> Bool {
        shouldPresent(revision: revision, visible: visible, thumbnail: thumbnail, streaming: streaming, now: now)
    }
}

@Test func desktopPresentationOnlyDisplaysNewDamageAndCoalescesToSixtyHz() {
    var display = DesktopPresentation()
    #expect(display.tick(0, at: 0) == false)
    #expect(display.tick(1, at: 1) == true)
    #expect(display.interval(now: 1) == 1.0 / 60)
    #expect(display.tick(2, at: 1 + 1.0 / 120) == false)
    #expect(display.tick(2, at: 1 + 1.0 / 60) == true)
    #expect(display.tick(2, at: 1.5) == false)
    #expect(display.tick(2, at: 3) == false)
    #expect(display.interval(now: 3) == 0.1)
    #expect(display.tick(10, at: 3.01) == true)
    #expect(display.interval(now: 3.01) == 1.0 / 60)
}

@Test func desktopPresentationSuppressesHiddenFramesAndRevealsTheCurrentFrame() {
    var display = DesktopPresentation()
    #expect(display.tick(7, at: 5) == true)
    #expect(display.tick(7, at: 5.001, visible: false) == false)
    #expect(display.interval(now: 5.001) == 0.25)
    #expect(display.tick(7, at: 5.002) == true)
    #expect(display.tick(9, at: 6, visible: false, streaming: true) == false)
    #expect(display.tick(10, at: 7, visible: false, streaming: true) == false)
    #expect(display.tick(10, at: 7.001, streaming: true) == true)
}

@Test func desktopPresentationLimitsThumbnailsAndRestoresFullSpeedOnSelection() {
    var display = DesktopPresentation()
    let accepted = (0..<60).filter { index in
        display.tick(UInt64(index + 1), at: 1000 + Double(index) / 60, thumbnail: true)
    }
    #expect(accepted == Array(stride(from: 0, to: 60, by: 4)))
    #expect(display.interval(now: 1001) == 1.0 / 15)
    #expect(display.tick(61, at: 1001) == true)
    #expect(display.tick(62, at: 1001 + 1.0 / 60) == true)
}

@Test func desktopPresentationDrainsBufferedVideoAfterTheFinalArrivalAndSlowsWhenIdle() {
    var display = DesktopPresentation()
    #expect(display.tick(0, at: 0, streaming: true) == false)
    // A full queue holds 24 frames and the decoder accepts at most four per pass.
    for index in 0..<6 {
        #expect(display.tick(24, at: Double(index) / 15, thumbnail: true, streaming: true) == true)
    }
    #expect(display.interval(now: 1) == 0.1)
    #expect(display.tick(24, at: 1, streaming: true) == true)
    #expect(display.tick(24, at: 1.02, streaming: true) == false)
    #expect(display.tick(24, at: 1.1, streaming: true) == true)
    #expect(display.tick(25, at: 1.12, streaming: true) == true)
    #expect(display.interval(now: 1.12) == 1.0 / 60)
}

@Test func desktopPresentationDebouncesStablePixelRequestsAndSuppressesDuplicates() {
    var display = DesktopPresentation()
    let a = CGSize(width: 1440, height: 900), b = CGSize(width: 1920, height: 1080)
    #expect(display.resize(for: a, now: 0) == nil)
    #expect(display.resize(for: b, now: 0.2) == nil)
    #expect(display.resize(for: a, now: 0.4) == nil)
    #expect(display.resize(for: a, now: 0.699) == nil)
    #expect(display.resize(for: a, now: 0.7) == a)
    #expect(display.resize(for: b, now: 1) == nil)
    #expect(display.resize(for: a, now: 1.1) == nil)
    #expect(display.resize(for: a, now: 2) == nil)
    #expect(display.resize(for: b, now: 2.1) == nil)
    #expect(display.resize(for: b, now: 2.5) == b)
}

@Test func desktopPresentationCancelsInvalidOrNonDynamicResizeAndResetsLastRequest() {
    var display = DesktopPresentation()
    let size = CGSize(width: 1440, height: 900)
    #expect(display.resize(for: size, now: 0) == nil)
    #expect(display.resize(for: size, now: 0.3) == size)
    #expect(display.resize(for: nil, now: 0.4) == nil)
    #expect(display.resize(for: size, now: 1) == nil)
    #expect(display.resize(for: size, now: 1.3) == size)
    let bad: [CGSize?] = [nil, .zero, CGSize(width: -1, height: 900),
                          CGSize(width: CGFloat.nan, height: 900), CGSize(width: 1440, height: CGFloat.infinity)]
    for (index, pixels) in bad.enumerated() {
        let start = TimeInterval(index + 2)
        #expect(display.resize(for: pixels, now: start) == nil)
        #expect(display.resize(for: size, now: start + 0.1) == nil)
        #expect(display.resize(for: pixels, now: start + 0.2) == nil)
        #expect(display.resize(for: size, now: start + 0.5) == nil)
        #expect(display.resize(for: size, now: start + 0.9) == size)
    }
}

@Test func desktopPresentationFitsDisplayControlBoundsBeforeDebouncing() {
    let cases: [(CGSize, CGSize)] = [
        (CGSize(width: 1441, height: 901), CGSize(width: 1440, height: 901)),
        (CGSize(width: 16000, height: 9000), CGSize(width: 8192, height: 4608)),
        (CGSize(width: 80, height: 160), CGSize(width: 200, height: 400)),
        (CGSize(width: 32000, height: 1), CGSize(width: 8192, height: 200)),
        (CGSize(width: 1, height: 32000), CGSize(width: 200, height: 8192)),
    ]
    for (input, expected) in cases {
        var display = DesktopPresentation()
        #expect(display.resize(for: input, now: 0) == nil)
        #expect(display.resize(for: expected, now: 0.3) == expected)
        #expect(display.resize(for: input, now: 1) == nil)
        #expect(display.resize(for: input, now: 2) == nil)
    }
}

@Test func desktopPresentationMaintainsCadenceWithSubMillisecondTimerJitter() {
    for thumbnail in [false, true] {
        let expected = thumbnail ? 150 : 600
        var display = DesktopPresentation()
        let ticks = (0..<600).filter { index in
            let now = 1000 + Double(index) / 60 + (index % 8 < 4 ? 0.0004 : 0)
            return display.tick(UInt64(index + 1), at: now, thumbnail: thumbnail)
        }
        #expect((expected - 1...expected).contains(ticks.count))
    }
}
