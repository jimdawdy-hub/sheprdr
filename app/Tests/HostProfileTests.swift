import AppKit
import Testing
@testable import SheprdrCompanion

@Test func hostProfileAudioCanFollowFocusOnlyWithAnExplicitWindowSetting() throws {
    let source = WorkspaceSettingsStore.starter
    let defaults = try WorkspaceConfig.load(Data(source.utf8))
    #expect(defaults.window.followFocusAudio == nil)
    for enabled in [false, true] {
        let text = source.replacingOccurrences(of: "[window]", with: "[window]\nfollow_focus_audio = \(enabled)")
        let config = try WorkspaceConfig.load(Data(text.utf8))
        #expect(config.window.followFocusAudio == enabled)
    }
}
