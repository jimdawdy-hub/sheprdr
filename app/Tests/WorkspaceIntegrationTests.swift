import AppKit
import Testing
@testable import SheprdrCompanion

struct WorkspaceIntegrationTests {
    private let minimal = """
    [window]
    zoom_hotkey = "ctrl+opt+shift+z"
    mac_hotkey = "ctrl+opt+shift+m"
    [clipboard]
    mode = "focused"
    max_bytes = 1048576
    [[tiles]]
    id = "mac"
    label = "Mac"
    kind = "mac_anchor"

    """

    @Test func worksWithoutCotalInstalledOrConfigured() throws {
        let workspace = try WorkspaceConfig.load(Data(minimal.utf8))
        #expect(workspace.cotal.space == "main")
        #expect(workspace.cotal.executable.lastPathComponent == "cotal")
        #expect(workspace.cotal.agentTiles.isEmpty)
    }

    @Test func onlyExplicitTrueEnablesCotal() throws {
        let legacy = minimal + """
        [cotal]
        executable = "/usr/bin/false"
        space = "team"
        [cotal.agent_tiles]
        "desk" = "mac"
        """
        for text in [minimal, legacy, WorkspaceSettingsStore.starter, minimal + "[cotal]\nenabled = false"] {
            let config = try WorkspaceConfig.load(Data(text.utf8))
            #expect(!config.cotal.enabled)
        }
        let old = try WorkspaceConfig.load(Data(legacy.utf8))
        #expect(old.cotal.agentTiles == ["desk": "mac"])
        #expect(old.cotal.space == "team")
        let enabled = try WorkspaceConfig.load(Data((minimal + "[cotal]\nenabled = true").utf8))
        #expect(enabled.cotal.enabled)
        #expect(throws: (any Error).self) {
            try WorkspaceConfig.load(Data((minimal + "[cotal]\nenabled = 'yes'").utf8))
        }
    }
}
