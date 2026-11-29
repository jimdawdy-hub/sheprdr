import Testing

@testable import SheprdrCompanion

@Test func rdpDrawCountsOnlyNewRevisionsAndRecordsCoalescedUpdates() {
    var statistics = RDPDrawStatistics()
    let revisions: [UInt64] = [1, 1, 4, 3, 5]
    for revision in revisions {
        statistics.recordDraw(revision: revision)
    }
    #expect(statistics.latestRevision == 5)
    #expect(statistics.drawn == 3)
    #expect(statistics.coalesced == 2)
}

@Test func moonlightFrameGapsIgnoreTheStartingOffsetAndHandleSequenceWrap() {
    var statistics = MoonlightInputStatistics()
    for sequence in [UInt32.max - 1, 1, 1, 0, 3] {
        statistics.recordSubmission(sequence: sequence)
    }
    #expect(statistics.submitted == 5)
    #expect(statistics.missingBeforeRenderer == 3)
}
