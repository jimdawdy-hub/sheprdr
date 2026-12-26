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

@Test @MainActor func tileAccessoriesKeepClipboardPolicyAcrossSessionAndLayoutChanges() throws {
    let card = try accessoryCard()
    let button = card.sendClipboard
    let sunshine = try accessoryCard(.moonlight)
    card.oneWayClipboard = true
    for profile in [card.tile, sunshine.tile, card.tile] {
        card.updateProfile(profile, pendingReconnect: false)
        card.hasLiveDesktop = true
        card.updateClipboard(state: "connected")
        #expect(button.isEnabled && !button.isHidden)
        #expect(button.toolTip?.contains("Mac → guest only") == true)
        #expect(button.toolTip?.contains("Two-way") == false)
        card.clipboardDisabled = true
        card.hasLiveDesktop = false
        card.isThumbnail = true
        card.layoutSubtreeIfNeeded()
        card.updateClipboard(state: "focused")
        card.hasLiveDesktop = true
        card.isThumbnail = false
        card.layoutSubtreeIfNeeded()
        #expect(!button.isEnabled && button.isHidden)
        card.clipboardDisabled = false
        card.layoutSubtreeIfNeeded()
        #expect(button.isEnabled && !button.isHidden)
        #expect(button.toolTip?.contains("Mac → guest only") == true)
        #expect(button.toolTip?.contains("Clipboard sharing") == true)
    }
    card.oneWayClipboard = false
    #expect(button.toolTip?.contains("Two-way") == true)
    #expect(button.toolTip?.contains("Mac → guest only") == false)
}

@Test @MainActor func tileAccessoriesMoveTelemetryToTheTitleTooltipOnNarrowCards() throws {
    let card = try accessoryCard(.moonlight, width: 580)
    let video = try #require(card.video)
    let measurement = "58 fps · 12 ms"
    let detail = "58 fps · 12 ms latency · 2 dropped frames"
    card.showAgents([CotalRosterCard(name: "Studio", status: "busy", activity: nil, unmapped: false)], stale: false)
    card.showTelemetry(measurement, detail: detail)
    card.layoutSubtreeIfNeeded()
    let labels = card.subviews.compactMap { $0 as? NSTextField }
    let title = try #require(labels.first { $0.stringValue == card.tile.label })
    let telemetry = try #require(labels.first { $0.stringValue == measurement })
    let agent = try #require(labels.first { $0.stringValue.contains("Studio") })
    for width: CGFloat in [580, 275, 180, 580] {
        card.frame.size.width = width
        card.layoutSubtreeIfNeeded()
        let views = card.subviews.filter { !$0.isHidden && $0.frame.minY < video.frame.minY }
        for item in views {
            #expect(card.bounds.contains(item.frame) && item.frame.maxY <= video.frame.minY)
            #expect(!views.contains { item !== $0 && item.frame.intersects($0.frame) })
        }
        #expect(title.frame.width >= 32)
        if width >= 275 { #expect(!agent.isHidden && agent.frame.width >= 32) }
        if width == 580 {
            #expect(!telemetry.isHidden && telemetry.frame.width >= telemetry.intrinsicContentSize.width)
            #expect(telemetry.toolTip == detail)
        } else {
            #expect(telemetry.isHidden && title.toolTip?.contains(detail) == true)
        }
    }
    card.showTelemetry(nil, detail: nil)
    card.layoutSubtreeIfNeeded()
    #expect(telemetry.isHidden && title.toolTip == card.tile.label)
}
#endif
