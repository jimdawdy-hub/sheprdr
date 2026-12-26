import Foundation
import Testing
@testable import SheprdrCompanion

struct WorkspaceConfigTests {
    @Test func hostOperationsAcceptOnlySingleSSHDestinations() {
        for destination in ["office-host", "user.name@desktop.local", "lab_2"] {
            #expect(WorkspaceConfig.isSSHTarget(destination))
        }
        for destination in ["", "-oProxyCommand=bad", "host\nhostname", "user@-p", "vm;echo", "vm:/tmp", "@", "a@b@c"] {
            #expect(!WorkspaceConfig.isSSHTarget(destination))
        }
    }

    @Test func validatesRecoveryAndDynamicDisplayOptions() throws {
        let source = try String(contentsOf: example, encoding: .utf8)
        for (prefix, setting) in [("[window]", "auto_reconnect = 3"),
                                  ("id = \"vm100\"", "auto_reconnect = 'yes'"),
                                  ("id = \"vm104\"", "dynamic_resolution = 'fixed'"),
                                  ("id = \"omarchy\"", "dynamic_resolution = true"),
                                  ("id = \"mac\"", "dynamic_resolution = false"),
                                  ("id = \"mac\"", "auto_reconnect = true")] {
            let invalid = source.replacingOccurrences(of: prefix, with: prefix + "\n" + setting)
            #expect(throws: (any Error).self) { try WorkspaceConfig.load(Data(invalid.utf8)) }
        }
    }

    struct InvalidSetting: Sendable {
        let original: String
        let replacement: String
        let field: String

        init(_ original: String, _ replacement: String, _ field: String) {
            self.original = original
            self.replacement = replacement
            self.field = field
        }
    }

    private let example = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("config.example.toml")

    @Test func loadsAllTilesAndResolvesExampleAgents() throws {
        let config = try WorkspaceConfig.load(Data(contentsOf: example))

        #expect(config.tiles.map(\.id) == ["mac", "vm100", "vm104", "omarchy"])
        #expect(config.tile(forAgent: "codex")?.id == "vm100")
        #expect(config.tile(forAgent: "mac-codex")?.id == "mac")
    }

    @Test func normalizesTheRDPFingerprintWithoutChangingUsername() throws {
        let source = try String(contentsOf: example, encoding: .utf8)
        let fingerprint = Array(repeating: "A4", count: 32).joined(separator: ":")
        let updated = source.replacingOccurrences(
            of: "host = \"desktop\"",
            with: "host = \"desktop\"\nusername = \"jim\"\ncertificate_sha256 = \"\(fingerprint)\""
        )
        let config = try WorkspaceConfig.load(Data(updated.utf8))
        let tile = try #require(config.tiles.first { $0.id == "vm100" })
        #expect(tile.username == "jim")
        #expect(tile.normalizedCertificateSHA256 == String(repeating: "a4", count: 32))
    }

    @Test func readsTheOptionalClipboardSession() throws {
        let source = try String(contentsOf: example, encoding: .utf8)
        let custom = source.replacingOccurrences(
            of: "ssh_target = \"vm100\"",
            with: "ssh_target = \"vm100\"\nclipboard_session = \"xrdp-12\""
        )
        let config = try WorkspaceConfig.load(Data(custom.utf8))
        #expect(config.tiles.first { $0.id == "vm100" }?.clipboardSession == "xrdp-12")
        #expect(config.tiles.first { $0.id == "vm104" }?.clipboardSession == nil)
    }

    @Test(arguments: [
        InvalidSetting("\"codex\" = \"vm100\"", "\"codex\" = \"missing\"", "cotal.agent_tiles.codex"),
        InvalidSetting("id = \"vm104\"", "id = \"vm100\"", "tiles[vm100].id"),
        InvalidSetting("kind = \"mac_anchor\"", "kind = \"rdp\"", "tiles.kind"),
        InvalidSetting("ctrl+opt+shift+m", "shift+ctrl+option+z", "window.mac_hotkey"),
        InvalidSetting("ctrl+opt+shift+m", "cmd+cmd+m", "window.mac_hotkey"),
        InvalidSetting("ctrl+opt+shift+m", "shift+ctrl+option+q", "window.mac_hotkey"),
        InvalidSetting("width = 1280", "width = 0", "tiles[vm100].width"),
        InvalidSetting("port = 3389", "port = 65536", "tiles[vm100].port"),
        InvalidSetting("host = \"desktop\"", "host = \"desktop\"\ncertificate_sha256 = \"wrong\"", "tiles[vm100].certificate_sha256"),
        InvalidSetting("host = \"desktop\"", "host = \"desktop\"\ncertificate_sha256 = \"\(String(repeating: "aa", count: 32))wrong\"", "tiles[vm100].certificate_sha256"),
        InvalidSetting("host = \"desktop\"", "host = \"desktop\"\nusername = \"  \"", "tiles[vm100].username"),
        InvalidSetting("host = \"omarchyvm\"", "host = \"omarchyvm\"\nusername = \"jim\"", "tiles[omarchy].username"),
        InvalidSetting("host = \"desktop\"", "host = \"https://desktop\"", "tiles[vm100].host"),
        InvalidSetting("ssh_target = \"vm100\"", "ssh_target = \"-v\"", "tiles[vm100].ssh_target"),
        InvalidSetting("ssh_target = \"vm100\"", "ssh_target = \"vm100\"\nclipboard_session = \"../wrong\"", "tiles[vm100].clipboard_session"),
        InvalidSetting("ssh_target = \"vm100\"", "clipboard_session = \"xrdp-12\"", "tiles[vm100].clipboard_session"),
        InvalidSetting("kind = \"mac_anchor\"", "kind = \"mac_anchor\"\nclipboard_session = \"local\"", "tiles[mac].clipboard_session"),
        InvalidSetting("codec = \"h264\"", "codec = \"unknown\"", "tiles[omarchy].codec"),
        InvalidSetting("fps = 30", "fps = 0", "tiles[omarchy].fps"),
        InvalidSetting("mode = \"focused\"", "mode = \"invalid\"", "clipboard.mode"),
        InvalidSetting("max_bytes = 1048576", "max_bytes = 1048577", "clipboard.max_bytes"),
        InvalidSetting("space = \"main\"", "space = \"--json\"", "cotal.space"),
        InvalidSetting("~/.local/bin/cotal", "cotal", "cotal.executable"),
        InvalidSetting("port = 3389", "port = 3389\nwindow_title = \"Same\"", "tiles[vm104].window_title"),
    ])
    func rejectsInvalidSettings(_ setting: InvalidSetting) throws {
        let source = try String(contentsOf: example, encoding: .utf8)
        let invalid = source.replacingOccurrences(of: setting.original, with: setting.replacement)
        try #require(source != invalid)

        do {
            _ = try WorkspaceConfig.load(Data(invalid.utf8))
            Issue.record("Accepted invalid \(setting.field)")
        } catch {
            #expect(error.localizedDescription.contains(setting.field))
        }
    }
}
