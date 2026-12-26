import Foundation
import Testing
@testable import SheprdrCompanion

@Test func setupIsOnlyAutomaticOnFirstUseEvenIfSkipped() {
    let suite = "SheprdrTests-" + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let url = URL(fileURLWithPath: "/tmp/test-workspace.toml")
    #expect(WorkspaceFirstUse.shouldOpenSetup(at: url, hasGuests: false, defaults: defaults))
    #expect(!WorkspaceFirstUse.shouldOpenSetup(at: url, hasGuests: false, defaults: defaults))
    let existing = URL(fileURLWithPath: "/tmp/existing-workspace.toml")
    #expect(!WorkspaceFirstUse.shouldOpenSetup(at: existing, hasGuests: true, defaults: defaults))
    #expect(!WorkspaceFirstUse.shouldOpenSetup(at: existing, hasGuests: false, defaults: defaults))
}

@Test func reflowsGuestsAcrossAvailableSpace() {
    let wide = CGSize(width: 1000, height: 650)
    let one = GuestGridLayout.frames(count: 1, available: wide)
    #expect(one == [CGRect(origin: .zero, size: wide)])
    let three = GuestGridLayout.frames(count: 3, available: wide)
    #expect(three.count == 3)
    for pair in three.indices {
        #expect(three[pair].width >= 275)
        #expect(three[pair].maxX <= wide.width)
        #expect(!three.dropFirst(pair + 1).contains { $0.intersects(three[pair]) })
    }
    #expect(three.last?.maxX == wide.width)
    let narrow = GuestGridLayout.frames(count: 6, available: CGSize(width: 420, height: 380))
    #expect(narrow.allSatisfy { $0.width == 420 })
    #expect((narrow.last?.maxY ?? 0) > 380)
}

@Test func incompleteRowsKeepTheGridColumnWidth() {
    let frames = GuestGridLayout.frames(count: 5, available: CGSize(width: 1100, height: 720))
    #expect(frames.count == 5)
    #expect(frames[0].width < 550)
    #expect(frames.allSatisfy { $0.size == frames[0].size })
}
