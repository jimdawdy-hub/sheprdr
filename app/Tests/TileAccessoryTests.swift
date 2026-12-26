#if canImport(CSheprdrRDP)
import AppKit
import Testing
@testable import SheprdrCompanion

@MainActor
private func accessoryCard(_ kind: WorkspaceConfig.Kind = .rdp, width: CGFloat = 275) throws -> NativeTileCard {
    _ = NSApplication.shared
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store = try WorkspaceSettingsStore(url: file)
    var profile = WorkspaceProfile(host: "127.0.0.1", kind: kind)
    profile.label = "Workbench"
    let card = try NativeTileCard(tile: store.preview(profile: profile))
    card.frame = NSRect(x: 0, y: 0, width: width, height: 205)
    card.layoutSubtreeIfNeeded()
    return card
}

@Test @MainActor func tileAccessoriesReflectReadyAudioAndPrioritizeBroadcastOverFocus() throws {
    let card = try accessoryCard()
    let speaker = card.speakerButton
    let muted = try #require(speaker.image)
    #expect(!card.audible && speaker.state == .off && !speaker.isEnabled)
    #expect(speaker.toolTip?.contains("Unmute") == true)
    card.showConnecting()
    #expect(!speaker.isEnabled)
    card.showReady(NativeWorkspaceShellTests.ReadySession(), present: false)
    #expect(speaker.isEnabled)
    card.audible = true
    #expect(speaker.state == .on && speaker.image !== muted)
    #expect(speaker.accessibilityLabel()?.contains("Mute") == true)
    #expect(speaker.toolTip?.contains("Mute") == true)
    card.selected = true
    let layer = try #require(card.layer)
    let focused = layer.borderColor
    card.broadcasting = true
    card.selected = false
    card.selected = true
    let color = try #require(layer.borderColor.flatMap { NSColor(cgColor: $0)?.usingColorSpace(.sRGB) })
    #expect(layer.borderWidth == 3 && color.redComponent > 0.8 && color.greenComponent < 0.2)
    card.broadcasting = false
    #expect(layer.borderWidth == 2 && layer.borderColor == focused)
    card.isThumbnail = true
    card.layoutSubtreeIfNeeded()
    #expect(speaker.isHidden)
    card.isThumbnail = false
    card.layoutSubtreeIfNeeded()
    #expect(!speaker.isHidden && card.bounds.contains(speaker.frame))
    card.audible = false
    card.showEnded(.disconnected)
    #expect(!speaker.isEnabled && speaker.state == .off)
}
#endif
