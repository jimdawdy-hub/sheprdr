import Foundation
import Testing
@testable import SheprdrCompanion

@Test func physicalModifierKeysTranslateIndependently() {
    #expect(NativeKeyboard.virtualKey(for: 0x37) == 0x5b)
    #expect(NativeKeyboard.virtualKey(for: 0x36) == 0x5c)
    #expect(NativeKeyboard.virtualKey(for: 0x38) == 0xa0)
    #expect(NativeKeyboard.virtualKey(for: 0x3c) == 0xa1)
    #expect(NativeKeyboard.virtualKey(for: 0x3e) == 0xa3)
}

@Test func nativeKeyboardTranslatesOmarchyHotkeysAndNavigation() {
    #expect(NativeKeyboard.virtualKey(for: 0x24) == 0x0d)
    #expect(NativeKeyboard.virtualKey(for: 0x0c) == 0x51)
    #expect(NativeKeyboard.virtualKey(for: 0x7b) == 0x25)
    #expect(NativeKeyboard.virtualKey(for: 0x7c) == 0x27)
    #expect(NativeKeyboard.virtualKey(for: 0x75) == 0x2e)
    #expect(NativeKeyboard.virtualKey(for: 0xffff) == nil)
}

@Test func configuredHotkeysUsePhysicalKeysAndKeepMoonlightDisconnectDistinct() throws {
    let example = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("config.example.toml")
    let config = try WorkspaceConfig.load(Data(contentsOf: example))
    #expect(NativeKeyboard.shortcut(from: config.window.zoomHotkey) ==
        NativeShortcut(modifiers: [.control, .option, .shift], key: 0x06))
    #expect(NativeKeyboard.shortcut(from: config.window.macHotkey) != NativeInputRouter.moonlightDisconnect)
}
