import Foundation
import Testing
@testable import SheprdrCompanion

struct WorkspaceNavigatorTests {
    private func withDesktops(_ run: (WorkspaceSettingsStore, String, String) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try WorkspaceSettingsStore(url: url)
        let first = WorkspaceProfile(host: "first.test")
        let second = WorkspaceProfile(host: "second.test", kind: .moonlight)
        try store.save(profile: first)
        try store.save(profile: second)
        try run(store, first.id, second.id)
    }

    @Test func orderAndHiddenStateSurviveReopenWithoutChangingProfiles() throws {
        try withDesktops { store, first, second in
            #expect(store.config.desktopOrder.isEmpty)
            #expect(store.config.hiddenTiles.isEmpty)
            let profiles = store.config.tiles
            let stale = try WorkspaceSettingsStore(url: store.url)
            try store.saveArrangement(order: [second, first], hidden: [first])
            let reopened = try WorkspaceSettingsStore(url: store.url)
            #expect(reopened.config.desktopOrder == [second, first])
            #expect(reopened.config.hiddenTiles == [first])
            #expect(reopened.config.tiles == profiles)
            let saved = try Data(contentsOf: store.url)
            #expect(throws: WorkspaceEditError.self) {
                try stale.saveArrangement(order: [first, second], hidden: [])
            }
            #expect(throws: (any Error).self) {
                try reopened.saveArrangement(order: [first, first], hidden: [])
            }
            #expect(throws: (any Error).self) {
                try reopened.saveArrangement(order: [first, second], hidden: ["mac"])
            }
            #expect(try Data(contentsOf: store.url) == saved)
            try reopened.saveArrangement(order: [first, second], hidden: [])
            #expect(try WorkspaceSettingsStore(url: store.url).config.hiddenTiles.isEmpty)
        }
    }

    @Test func namedWorkspacesKeepOrderedIDsAndProtectConcurrentEdits() throws {
        try withDesktops { store, first, second in
            let name = "Build #1 = \"Work.test\""
            #expect(store.config.workspaces.isEmpty)
            try store.saveWorkspace(name: name, tiles: [second, first])
            let other = try WorkspaceSettingsStore(url: store.url)
            #expect(other.config.workspaces == [name: [second, first]])
            try other.saveWorkspace(name: "Test", tiles: [second])
            try store.saveWorkspace(name: name, tiles: [first])
            #expect(store.config.workspaces == [name: [first], "Test": [second]])
            let saved = try Data(contentsOf: store.url)
            #expect(throws: WorkspaceEditError.self) { try other.saveWorkspace(name: name, tiles: nil) }
            #expect(throws: (any Error).self) { try store.saveWorkspace(name: " ", tiles: [first]) }
            #expect(throws: (any Error).self) { try store.saveWorkspace(name: name, tiles: [first, first]) }
            #expect(throws: (any Error).self) { try store.saveWorkspace(name: name, tiles: ["missing"]) }
            #expect(try Data(contentsOf: store.url) == saved)
            try store.saveWorkspace(name: name, tiles: nil)
            #expect(try WorkspaceSettingsStore(url: store.url).config.workspaces == ["Test": [second]])
        }
    }
}
