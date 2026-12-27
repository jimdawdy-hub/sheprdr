import Foundation
import Security
import Testing
@testable import SheprdrCompanion

struct WorkspaceSettingsStoreTests {
    @Test(arguments: ["none", "mac_to_guest", "shared", "focused"])
    func releaseClipboardModesSurviveProfileEditsWithoutEnablingCotal(_ mode: String) throws {
        try withConfig { url in
            let setting = "mode = '\(mode)' # keep direction"
            let source = WorkspaceSettingsStore.starter
                .replacingOccurrences(of: "mode = \"focused\"", with: setting)
                .replacingOccurrences(of: "enabled = false\n", with: "")
            try source.write(to: url, atomically: true, encoding: .utf8)
            let store = try WorkspaceSettingsStore(url: url)
            #expect(store.config.clipboard.mode == mode && !store.config.cotal.enabled)
            try store.save(profile: WorkspaceProfile(host: "desk.test"))
            let reopened = try WorkspaceSettingsStore(url: url)
            #expect(reopened.config.clipboard.mode == mode && !reopened.config.cotal.enabled)
            #expect(try String(contentsOf: url, encoding: .utf8).contains(setting))
        }
    }

    @Test func clipboardPreferencePreservesCommentsAndRejectsConcurrentDirectionChanges() throws {
        try withConfig { url in
            let starter = WorkspaceSettingsStore.starter
                .replacingOccurrences(of: "mode = \"focused\"", with: "mode = 'mac_to_guest' # direction")
            try starter.write(to: url, atomically: true, encoding: .utf8)
            let first = try WorkspaceSettingsStore(url: url)
            let second = try WorkspaceSettingsStore(url: url)
            let saved = try first.save(clipboardMode: "none")
            #expect(saved.clipboard.mode == "none")
            #expect(throws: WorkspaceEditError.self) { try second.save(clipboardMode: "shared") }
            #expect(throws: (any Error).self) { try first.save(clipboardMode: "invalid") }
            let file = try String(contentsOf: url, encoding: .utf8)
            #expect(file == starter.replacingOccurrences(of: "'mac_to_guest'", with: "\"none\""))
        }
    }

    @Test func movingAnRDPProfileCannotTransferAConcurrentLoginOrCertificate() throws {
        try withConfig { url in
            let store = try WorkspaceSettingsStore(url: url)
            let initial = try store.save(profile: WorkspaceProfile(host: "desk.test"))
            let original = try #require(initial.tiles.last)
            var form = WorkspaceProfile(tile: original)
            form.port = 3390
            let source = try String(contentsOf: url, encoding: .utf8)
            let pin = String(repeating: "ab", count: 32)
            for field in ["username = 'guest'", "certificate_sha256 = '\(pin)'"] {
                let external = Data((source + field + "\n").utf8)
                try external.write(to: url, options: .atomic)
                #expect(throws: WorkspaceEditError.self) { try store.save(profile: form) }
                #expect(try Data(contentsOf: url) == external)
            }
            let renamed = source.replacingOccurrences(of: "label = \"desk.test\"", with: "label = 'Renamed'")
            try renamed.write(to: url, atomically: true, encoding: .utf8)
            let moved = try #require(try store.save(profile: form).tiles.last)
            #expect(moved.port == 3390 && moved.label == "Renamed")
        }
    }

    @Test func reconnectToggleRejectsAnExternalChangeUnderTheFileLock() throws {
        try withConfig { url in
            let stale = try WorkspaceSettingsStore(url: url)
            _ = try WorkspaceSettingsStore(url: url).saveAutoReconnect(true)
            let current = try Data(contentsOf: url)
            #expect(throws: WorkspaceEditError.self) { try stale.saveAutoReconnect(false) }
            #expect(try Data(contentsOf: url) == current)
        }
    }

    @Test func followFocusAudioRoundTripsWithoutOverwritingConcurrentEdits() throws {
        try withConfig { url in
            let store = try WorkspaceSettingsStore(url: url)
            let stale = try WorkspaceSettingsStore(url: url)
            #expect(store.config.window.followFocusAudio == nil)
            #expect(!FileManager.default.fileExists(atPath: url.path))
            let source = WorkspaceSettingsStore.starter.replacingOccurrences(
                of: "[window]\n", with: "[window]\nauto_reconnect = false # keep this choice\n")
            try source.write(to: url, atomically: true, encoding: .utf8)
            let enabled = try store.saveFollowFocusAudio(true)
            #expect(enabled.window.followFocusAudio == true && enabled.window.autoReconnect == false)
            let saved = try String(contentsOf: url, encoding: .utf8)
            #expect(saved.replacingOccurrences(of: "follow_focus_audio = true\n", with: "") == source)
            #expect(throws: WorkspaceEditError.self) { try stale.saveFollowFocusAudio(false) }
            #expect(try String(contentsOf: url, encoding: .utf8) == saved)

            let reopened = try WorkspaceSettingsStore(url: url)
            #expect(reopened.config.window.followFocusAudio == true)
            let annotated = saved.replacingOccurrences(of: "follow_focus_audio = true", with: "follow_focus_audio = true # audio")
            try annotated.write(to: url, atomically: true, encoding: .utf8)
            let disabled = try reopened.saveFollowFocusAudio(false)
            #expect(disabled.window.followFocusAudio == false)
            #expect(try WorkspaceSettingsStore(url: url).config.window.followFocusAudio == false)
            #expect(try String(contentsOf: url, encoding: .utf8) == annotated.replacingOccurrences(of: "true # audio", with: "false # audio"))
        }
    }

    @Test func profilesKeepRecoveryAndResolutionChoicesWithoutRewritingDefaults() throws {
        try withConfig { url in
            let store = try WorkspaceSettingsStore(url: url)
            let initial = try #require(try store.save(profile: WorkspaceProfile(host: "host.test")).tiles.last)
            #expect(initial.dynamicResolution == nil && initial.autoReconnect == nil)
            let source = try String(contentsOf: url, encoding: .utf8)
            try (source + "dynamic_resolution = false\nauto_reconnect = true\n").write(to: url, atomically: true, encoding: .utf8)
            let tile = try #require(try WorkspaceSettingsStore(url: url).config.tiles.last)
            var profile = WorkspaceProfile(tile: tile)
            #expect(profile.fields["auto_reconnect"] == "true")
            #expect(profile.fields["dynamic_resolution"] == "false")
            profile.kind = .moonlight
            let updated = try #require(try store.save(profile: profile).tiles.last)
            #expect(updated.dynamicResolution == nil && updated.autoReconnect == true)
            #expect(WorkspaceProfile(tile: updated).fields["auto_reconnect"] == "true")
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

    #if canImport(CSheprdrRDP)
    @Test func rdpPasswordIdentityFollowsTheApprovedCertificate() throws {
        try withConfig { url in
            let store = try WorkspaceSettingsStore(url: url)
            var profile = WorkspaceProfile(host: "desk.test")
            profile.username = "guest"
            profile.certificateSHA256 = Array(repeating: "AB", count: 32).joined(separator: ":")
            let original = try #require(try store.save(profile: profile).tiles.last)
            func account(_ tile: WorkspaceConfig.Tile, _ user: String = "guest") -> String? {
                RDPCredentials.identity(tile, username: user)?[kSecAttrAccount as String] as? String
            }
            let before = try #require(account(original))
            #expect(before != "desk.test:3389/guest")
            #expect(account(original, "other") != before)
            let forgotten = try #require(try store.forgetRDPCertificate(for: original).tiles.last)
            #expect(account(forgotten) == nil)
            let same = try #require(try store.trustRDP(String(repeating: "ab", count: 32), for: forgotten).tiles.last)
            #expect(account(same) == before)
            let reset = try #require(try store.forgetRDPCertificate(for: same).tiles.last)
            let replacement = try #require(try store.trustRDP(String(repeating: "cd", count: 32), for: reset).tiles.last)
            let after = try #require(account(replacement))
            #expect(after != before)
        }
    }
    #endif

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

    @Test func forgettingTheConfirmedPinPreservesOtherProfilesCommentsAndHandEdits() throws {
        try withConfig { url in
            let store = try WorkspaceSettingsStore(url: url)
            var second = WorkspaceProfile(host: "other.test")
            second.certificateSHA256 = String(repeating: "cd", count: 32)
            try store.save(profile: second)
            var profile = WorkspaceProfile(host: "desk.test")
            let pin = String(repeating: "ab", count: 32)
            profile.certificateSHA256 = pin
            profile.label = "Original name"
            profile.username = "guest"
            let original = try #require(try store.save(profile: profile).tiles.last)
            let uppercase = Array(repeating: "AB", count: 32).joined(separator: ":")
            let assignment = "certificate_sha256 = '\(uppercase)'"
            let external = try String(contentsOf: url, encoding: .utf8)
                .replacingOccurrences(of: "certificate_sha256 = \"\(pin)\"", with: assignment + " # check renewal")
                .replacingOccurrences(of: "Original name", with: "Renamed")
                + "custom_note = 'retained'\n"
            try external.write(to: url, atomically: true, encoding: .utf8)
            let result = try store.forgetRDPCertificate(for: original)
            let saved = try #require(result.tiles.first { $0.id == original.id })
            #expect(saved.label == "Renamed")
            #expect(saved.certificateSHA256 == nil)
            #expect(store.config.tiles.last?.certificateSHA256 == nil)
            let text = try String(contentsOf: url, encoding: .utf8)
            #expect(text == external.replacingOccurrences(of: assignment, with: ""))
        }
    }

    @Test func forgettingRequiresAnExistingPinAndAnUnchangedRDPEndpoint() throws {
        try withConfig { url in
            let store = try WorkspaceSettingsStore(url: url)
            var profile = WorkspaceProfile(host: "original.test")
            profile.username = "guest"
            let missing = try #require(try store.save(profile: profile).tiles.last)
            let unpinned = try Data(contentsOf: url)
            #expect(throws: WorkspaceEditError.self) { try store.forgetRDPCertificate(for: missing) }
            #expect(try Data(contentsOf: url) == unpinned)

            let pin = String(repeating: "ab", count: 32)
            let original = try #require(try store.trustRDP(pin, for: missing).tiles.last)
            let current = try String(contentsOf: url, encoding: .utf8)
            let changes = [
                (profile.id, "other-id"),
                ("host = \"original.test\"", "host = \"other.test\""),
                ("port = 3389", "port = 3390"),
                ("\"guest\"", "\"other\""),
                (pin, String(repeating: "cd", count: 32)),
                ("certificate_sha256 = \"\(pin)\"", ""),
            ]
            for (before, after) in changes {
                let external = Data(current.replacingOccurrences(of: before, with: after).utf8)
                try external.write(to: url, options: .atomic)
                _ = try WorkspaceConfig.load(external)
                #expect(throws: WorkspaceEditError.self) { try store.forgetRDPCertificate(for: original) }
                #expect(try Data(contentsOf: url) == external)
            }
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
