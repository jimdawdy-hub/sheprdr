#if canImport(CSheprdrRDP)
import AppKit
import Testing
@testable import SheprdrCompanion

@MainActor @Suite(.serialized)
struct RDPClipboardTests {
    @Test func cliphubUsesOnlySunshinePeersEvenInSharedMode() throws {
        let source = WorkspaceSettingsStore.starter + """

        [[tiles]]
        id = "one"
        label = "RDP desktop"
        kind = "rdp"
        host = "one.test"
        port = 3389
        width = 1280
        height = 800
        ssh_target = "rdp-peer"

        [[tiles]]
        id = "two"
        label = "Sunshine desktop"
        kind = "moonlight"
        host = "two.test"
        app = "Desktop"
        codec = "h264"
        width = 1280
        height = 800
        fps = 30
        ssh_target = "sunshine-peer"
        """
        for mode in ["focused", "shared"] {
            let config = try WorkspaceConfig.load(Data(source.replacingOccurrences(of: "focused", with: mode).utf8))
            let rdp = config.tiles.filter { $0.kind == .rdp }
            #expect(NativeClipboardController(config: config, profiles: rdp) { _ in } == nil)
            let controller = try #require(NativeClipboardController(config: config, profiles: config.tiles) { _ in })
            #expect(controller.arguments.contains { $0.contains("sunshine-peer") })
            #expect(!controller.arguments.contains { $0.contains("rdp-peer") })
        }
    }
}
#endif
