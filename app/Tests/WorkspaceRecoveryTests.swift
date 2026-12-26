#if canImport(CSheprdrRDP)
import AppKit
import Testing
@testable import SheprdrCompanion

extension NativeWorkspaceShellTests {
    @Test func globalReconnectSettingDefaultsOnAndPersistsWithoutTouchingOverrides() async throws {
        var location: URL?
        try await withWorkspace(configure: { url in
            location = url
            let store = try WorkspaceSettingsStore(url: url)
            var profile = WorkspaceProfile(tile: try #require(store.config.tiles.last))
            profile.autoReconnect = false
            try store.save(profile: profile)
        }) { _ in
            let file = try #require(location)
            @MainActor func toggle() throws -> NSMenuItem {
                let view = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
                return try #require(view.item(withTitle: "Auto-Reconnect"))
            }
            for enabled in [false, true] {
                let action = try toggle()
                #expect(action.state == (enabled ? .off : .on))
                let menu = try #require(action.menu)
                menu.performActionForItem(at: menu.index(of: action))
                let config = try WorkspaceSettingsStore(url: file).config
                #expect(config.window.autoReconnect == enabled)
                #expect(config.tiles.last?.autoReconnect == false)
                #expect(try toggle().state == (enabled ? .on : .off))
            }
        }
    }
}
#endif
