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

    @Test func manualCancellationInterruptsOnlyItsOwnAutomaticReconnect() async throws {
        try await withWorkspace(configure: { file in
            let store = try WorkspaceSettingsStore(url: file)
            var profile = WorkspaceProfile(tile: try #require(store.config.tiles.first { $0.kind == .rdp }))
            profile.host = "127.0.0.1"
            profile.port = 65534
            try store.save(profile: profile)
        }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let card = cards[0]
            let session = try attachReady(card, to: window)
            session.allowsAutomaticReconnect = true
            var attempts = 0
            shell.attach(session, profile: card.tile, reconnect: { attempts += 1 })
            let other = try attachReady(cards[1], to: window)
            other.allowsAutomaticReconnect = true
            var retries = 0
            shell.attach(other, profile: cards[1].tile, reconnect: { retries += 1 })
            let blocked = try attachReady(cards[2], to: window)
            shell.attach(blocked, profile: cards[2].tile, reconnect: { attempts += 1 })
            blocked.status = .failed("Certificate changed")
            other.status = .failed("Network connection lost")
            session.status = .failed("Network connection lost")
            for _ in 0..<100 where !card.status.stringValue.contains("2s") { try await Task.sleep(for: .milliseconds(10)) }
            #expect(card.primary.title == "Cancel" && card.status.stringValue.contains("2s"))
            #expect(card.status.toolTip?.contains("Network connection lost") == true)
            #expect(session.disconnected)
            if card.primary.title == "Cancel" { card.primary.performClick(nil) }
            #expect(card.primary.title == "Connect")
            #expect(cards[1].primary.title == "Cancel" && cards[2].primary.title == "Reconnect")
            try await Task.sleep(for: .milliseconds(2300))
            #expect(retries == 1)
            #expect(attempts == 0 && card.primary.title == "Connect" && NSApp.modalWindow == nil)
        }
    }

    @Test func recoveryRespectsLivePolicyAndRejectsObsoleteEndpoints() async throws {
        var url: URL?
        try await withWorkspace(configure: { file in
            url = file
            let store = try WorkspaceSettingsStore(url: file)
            for (i, tile) in store.config.tiles.dropFirst().enumerated() {
                var profile = WorkspaceProfile(tile: tile)
                profile.autoReconnect = i == 0 ? false : i == 1 ? nil : true
                try store.save(profile: profile)
            }
        }) { window in
            let file = try #require(url)
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let view = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            var attempts: [String] = []
            for card in cards {
                let session = try attachReady(card, to: window)
                session.allowsAutomaticReconnect = true
                let id = card.tile.id
                shell.attach(session, profile: card.tile, reconnect: { attempts.append(id) })
                session.status = .failed("Host unreachable")
            }
            for _ in 0..<100 where !cards[1].status.stringValue.contains("2s") { try await Task.sleep(for: .milliseconds(15)) }
            #expect(cards[0].primary.title == "Reconnect" && cards[1].primary.title == "Cancel" && cards[2].primary.title == "Cancel")
            let store = try WorkspaceSettingsStore(url: file)
            var changed = WorkspaceProfile(tile: cards[2].tile)
            changed.host = "different.invalid"
            try store.save(profile: changed)
            view.performActionForItem(at: view.indexOfItem(withTitle: "Auto-Reconnect"))
            #expect(cards[1].primary.title == "Connect" && cards[2].primary.title == "Connect")
            for card in cards[1...] {
                let session = try attachReady(card, to: window, generation: 2)
                session.allowsAutomaticReconnect = true
                let id = card.tile.id
                shell.attach(session, profile: card.tile, reconnect: { attempts.append(id) })
                session.status = .failed("Host unreachable")
            }
            for _ in 0..<100 where !cards[2].status.stringValue.contains("2s") { try await Task.sleep(for: .milliseconds(15)) }
            #expect(cards[1].primary.title == "Reconnect" && cards[2].primary.title == "Cancel")
            try await Task.sleep(for: .milliseconds(2300))
            #expect(attempts == [cards[2].tile.id])
        }
    }
}
#endif
