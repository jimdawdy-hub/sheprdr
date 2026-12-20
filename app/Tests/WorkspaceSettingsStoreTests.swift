import Foundation
import Testing
@testable import SheprdrCompanion

struct WorkspaceSettingsStoreTests {
    @Test func existingFocusedProfileKeepsItsModeAndConcurrentClipboardChoicesAreRespected() throws {
        try withConfig { url in
            let old = WorkspaceSettingsStore.starter.replacingOccurrences(of: "mode = \"shared\"", with: "mode = 'focused' # original")
            try old.write(to: url, atomically: true, encoding: .utf8)
            let first = try WorkspaceSettingsStore(url: url)
            let second = try WorkspaceSettingsStore(url: url)
            #expect(first.config.clipboard.mode == .focused)
            _ = try first.save(clipboardMode: .disabled)
            #expect(throws: WorkspaceEditError.self) { try second.save(clipboardMode: .shared) }
            #expect(try String(contentsOf: url, encoding: .utf8) == old.replacingOccurrences(of: "'focused'", with: "\"none\""))
        }
    }

    @Test func rememberingCorrectedLoginKeepsTheAccountBoundToItsDesktop() throws {
        try withConfig { url in
            let store = try WorkspaceSettingsStore(url: url)
            let initial = try store.save(profile: WorkspaceProfile(host: "desktop.example"))
            let original = try #require(initial.tiles.last)
            let login = #"DESKTOP\guest"#
            _ = try store.saveRDPUsername(login, for: original)
            let other = try WorkspaceSettingsStore(url: url)
            let saved = try #require(other.config.tiles.last)
            #expect(saved.username == login)
            var edited = WorkspaceProfile(tile: saved)
            edited.host = "replacement.example"
            _ = try other.save(profile: edited)
            #expect(throws: (any Error).self) { try store.saveRDPUsername("another", for: saved) }
            #expect(try WorkspaceSettingsStore(url: url).config.tiles.last?.username == login)
        }
    }

    @Test func trustingAnRDPGuestRemembersOnlyTheApprovedEndpoint() throws {
        try withConfig { url in
            let store = try WorkspaceSettingsStore(url: url)
            let initial = try store.save(profile: WorkspaceProfile(host: "first.example"))
            let tile = try #require(initial.tiles.last)
            let fingerprint = String(repeating: "ab", count: 32)
            var edited = WorkspaceProfile(tile: tile)
            edited.host = "second.example"
            let other = try WorkspaceSettingsStore(url: url)
            _ = try other.save(profile: edited)
            #expect(throws: (any Error).self) { try store.trustRDP(fingerprint, for: tile) }
            let second = try #require(other.config.tiles.last)
            _ = try store.trustRDP(fingerprint, for: second)
            #expect(try WorkspaceSettingsStore(url: url).config.tiles.last?.normalizedCertificateSHA256 == fingerprint)
            #expect(throws: (any Error).self) { try other.trustRDP(String(repeating: "cd", count: 32), for: second) }
        }
    }
    private func withConfig(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory.appendingPathComponent("config.toml"))
    }

    @Test func portableStarterIsOnlyWrittenOnSave() throws {
        try withConfig { url in
            let store = try WorkspaceSettingsStore(url: url)
            #expect(!FileManager.default.fileExists(atPath: url.path))
            #expect(store.config.tiles.map(\.kind) == [.macAnchor])
            var profile = WorkspaceProfile(host: "desk.example.test")
            profile.label = "My desktop"
            profile.sessionType = "wayland"
            let config = try store.save(profile: profile)
            #expect(config.tiles.count == 2)
            let reopened = try WorkspaceSettingsStore(url: url)
            #expect(reopened.config.tiles.last?.label == "My desktop")
            #expect(reopened.config.tiles.last?.effectiveSessionType == "wayland")
        }
    }
    @Test func editingPreservesCommentsUnknownKeysAndIndependentHandEdits() throws {
        try withConfig { url in
            let store = try WorkspaceSettingsStore(url: url)
            var draft = WorkspaceProfile(host: "desktop")
            draft.label = "Old"
            let original = try store.save(profile: draft)
            var edit = WorkspaceProfile(tile: try #require(original.tiles.last))
            edit.label = "New # \"quoted\""
            let external = try String(contentsOf: url, encoding: .utf8)
                .replacingOccurrences(of: "label = \"Old\"", with: "label = 'Old' # keep this")
                + "\nuser_note = '''\n[[tiles]]\nlabel = 'unrelated'\n'''\n"
            try external.write(to: url, atomically: true, encoding: .utf8)
            let config = try store.save(profile: edit)
            #expect(config.tiles.last?.label == edit.label)
            let saved = try String(contentsOf: url, encoding: .utf8)
            #expect(saved.contains(" # keep this"))
            #expect(saved.hasSuffix("\nuser_note = '''\n[[tiles]]\nlabel = 'unrelated'\n'''\n"))
            #expect(try WorkspaceSettingsStore(url: url).config.tiles.last?.id == edit.id)
        }
    }

    @Test func validatesHotkeysBeforeReplacingAnExistingFile() throws {
        try withConfig { url in
            let store = try WorkspaceSettingsStore(url: url)
            let config = try store.save(zoomHotkey: "cmd+shift+x", macHotkey: "cmd+shift+y")
            #expect(config.window.zoomHotkey.key == "x")
            let bytes = try Data(contentsOf: url)
            #expect(throws: (any Error).self) {
                try store.save(zoomHotkey: "cmd+x", macHotkey: "command+x")
            }
            #expect(throws: (any Error).self) {
                try store.save(zoomHotkey: "shift+opt+ctrl+q", macHotkey: "cmd+x")
            }
            #expect(try Data(contentsOf: url) == bytes)
        }
    }

    @Test func refusesAnEditIfItsFieldChangedExternally() throws {
        try withConfig { url in
            let store = try WorkspaceSettingsStore(url: url)
            let first = try store.save(profile: WorkspaceProfile(host: "first.example"))
            var form = WorkspaceProfile(tile: try #require(first.tiles.last))
            let other = try WorkspaceSettingsStore(url: url)
            var secondForm = form
            secondForm.label = "Changed on disk"
            _ = try other.save(profile: secondForm)
            let bytes = try Data(contentsOf: url)
            form.label = "Changed in this form"
            #expect(throws: (any Error).self) { try store.save(profile: form) }
            #expect(try Data(contentsOf: url) == bytes)
        }
    }
    @Test func changingTransportKeepsIdentityAndClearsIncompatibleFields() throws {
        try withConfig { url in
            let store = try WorkspaceSettingsStore(url: url)
            var rdp = WorkspaceProfile(host: "fd7a:115c:a1e0::abcd")
            rdp.username = "guest"
            rdp.certificateSHA256 = String(repeating: "ab", count: 32)
            rdp.sshTarget = "guest@workstation"
            let first = try store.save(profile: rdp)
            var stream = WorkspaceProfile(tile: try #require(first.tiles.last))
            stream.kind = .moonlight
            let final = try store.save(profile: stream)
            let tile = try #require(final.tiles.last)
            #expect(tile.id == rdp.id)
            #expect(tile.host == rdp.host)
            #expect(tile.port == nil)
            #expect(tile.certificateSHA256 == nil)
            #expect(tile.username == nil)
            #expect(tile.sshTarget == rdp.sshTarget)
            #expect(tile.effectiveSessionType == "wayland")
            #expect(tile.app == "Desktop")
        }
    }

    @Test func invalidSessionCannotReplaceValidConfiguration() throws {
        try withConfig { url in
            let store = try WorkspaceSettingsStore(url: url)
            let initial = try store.save(profile: WorkspaceProfile(host: "test.example"))
            let bytes = try Data(contentsOf: url)
            var invalid = WorkspaceProfile(tile: try #require(initial.tiles.last))
            invalid.sessionType = "fake"
            #expect(throws: (any Error).self) { try store.save(profile: invalid) }
            #expect(try Data(contentsOf: url) == bytes)
        }
    }
}
