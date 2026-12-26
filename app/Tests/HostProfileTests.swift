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

@Test func hostProfileRejectsInvalidOrInapplicableHostSettings() throws {
    let starter = WorkspaceSettingsStore.starter
    let fields = ["telemetry = false", "upload_directory = '~/Downloads'", "wake_mac = '02:00:00:00:00:01'"]
    for field in fields {
        #expect(throws: (any Error).self) { try WorkspaceConfig.load(Data((starter + "\n" + field).utf8)) }
    }
    for kind in [WorkspaceConfig.Kind.rdp, .moonlight] {
        let defaults = WorkspaceProfile(host: "host.test", kind: kind).fields
        let guest = starter + "\n[[tiles]]\n" + defaults.map { "\($0.key) = \($0.value)\n" }.joined()
        _ = try WorkspaceConfig.load(Data((guest + fields.joined(separator: "\n")).utf8))
        for bad in ["telemetry = true", "wake_mac = 'ff:ff:ff:ff:ff:ff'", "upload_directory = '~/../unsafe'"] {
            #expect(throws: (any Error).self) { try WorkspaceConfig.load(Data((guest + bad).utf8)) }
        }
    }
}
