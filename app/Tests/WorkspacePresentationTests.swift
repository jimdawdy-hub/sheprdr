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

@Test func setupHistoryRespectsTheProcessDefaultsMode() throws {
    let suite = "SheprdrTests-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let key = "workspaceOpened:" + url.standardizedFileURL.path
    let ephemeral = ProcessInfo.processInfo.environment["SHEPRDR_EPHEMERAL_DEFAULTS"]?.isEmpty == false
    if ephemeral { defaults.register(defaults: [key: true]) }
    #expect(WorkspaceFirstUse.shouldOpenSetup(at: url, hasGuests: false, defaults: defaults))
    #expect(!WorkspaceFirstUse.shouldOpenSetup(at: url, hasGuests: false, defaults: defaults))
    let persisted = defaults.persistentDomain(forName: suite) ?? [:]
    if ephemeral {
        #expect(persisted.isEmpty)
    } else {
        #expect(persisted[key] as? Bool == true)
    }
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

@Test func filmstripPreservesReadableThumbnailsWhenTheRowMustScroll() {
    let size = CGSize(width: 510, height: 460)
    for count in [2, 5, 80] {
        let frames = GuestGridLayout.frames(count: count, available: size, mode: .hero)
        #expect(frames.count == count)
        #expect(frames[0].width == size.width)
        #expect(frames[0].height > size.height * 0.68)
        #expect(frames[0].height <= size.height * 0.75)
        #expect(frames.dropFirst().allSatisfy {
            $0.size.width >= 180 && $0.height >= 120 && $0.minY > frames[0].maxY && $0.maxY <= size.height
        })
        #expect(zip(frames.dropFirst(), frames.dropFirst(2)).allSatisfy { $0.maxX < $1.minX })
        if count >= 5 { #expect((frames.last?.maxX ?? 0) > size.width) }
    }
    #expect(GuestGridLayout.frames(count: 1, available: size, mode: .hero) == [CGRect(origin: .zero, size: size)])
}

@Test func filmstripAndSplitNeverProduceNegativeOrOverlappingFramesAtTinySizes() {
    let tiny = CGSize(width: 4, height: 5)
    let split = GuestGridLayout.frames(count: 2, available: tiny, mode: .split)
    #expect(split.allSatisfy { $0.size.width > 0 && $0.minX >= 0 && $0.maxX <= tiny.width })
    #expect(split[0].maxX <= split[1].minX)
    let hero = GuestGridLayout.frames(count: 4, available: tiny, mode: .hero)
    #expect(hero.allSatisfy { $0.size.width > 0 && $0.size.height > 0 && $0.minY >= 0 && $0.maxY <= tiny.height })
    #expect(hero[0].maxY <= hero[1].minY)
}
