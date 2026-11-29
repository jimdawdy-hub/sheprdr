import Foundation
import Testing
@testable import SheprdrCompanion

struct WorkspaceConfigTests {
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

    @Test(arguments: [
        InvalidSetting("\"codex\" = \"vm100\"", "\"codex\" = \"missing\"", "cotal.agent_tiles.codex"),
        InvalidSetting("id = \"vm104\"", "id = \"vm100\"", "tiles[vm100].id"),
        InvalidSetting("kind = \"mac_anchor\"", "kind = \"rdp\"", "tiles.kind"),
        InvalidSetting("cmd+shift+m", "shift+cmd+enter", "window.mac_hotkey"),
        InvalidSetting("cmd+shift+m", "cmd+cmd+m", "window.mac_hotkey"),
        InvalidSetting("width = 1280", "width = 0", "tiles[vm100].width"),
        InvalidSetting("port = 3389", "port = 65536", "tiles[vm100].port"),
        InvalidSetting("host = \"desktop\"", "host = \"https://desktop\"", "tiles[vm100].host"),
        InvalidSetting("ssh_target = \"vm100\"", "ssh_target = \"-v\"", "tiles[vm100].ssh_target"),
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
