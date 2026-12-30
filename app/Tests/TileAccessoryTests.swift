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

@Test @MainActor func tileMediaButtonsStayImageOnlyAfterTurningOnAndOff() throws {
    let card = try accessoryCard()
    for active in [true, false] {
        card.audible = active
        card.showMicrophone(active ? .capturing : .off)
        card.showCamera(active ? .capturing : .off)
        for (button, action) in [
            (card.speakerButton, active ? "Mute desktop audio" : "Unmute desktop audio"),
            (card.microphoneButton, active ? "Stop Sharing Microphone" : "Share Microphone"),
            (card.cameraButton, active ? "Stop Sharing Camera" : "Share Camera")
        ] {
            #expect(button.image != nil)
            #expect(button.imagePosition == .imageOnly, "\(action)")
            #expect(button.title.contains(action))
            #expect(button.toolTip == button.title)
            #expect(button.accessibilityLabel() == button.title)
        }
    }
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

@MainActor
private final class AccessoryDrop: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard.withUniqueName()
    var draggingSource: Any?
    var draggingDestinationWindow: NSWindow?
    var draggingSourceOperationMask: NSDragOperation = .copy
    let draggingLocation = NSPoint.zero
    let draggedImageLocation = NSPoint.zero
    nonisolated var draggedImage: NSImage? { nil }
    let draggingSequenceNumber = 1
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight = .none
    func resetSpringLoading() {}
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?,
        classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

@Test @MainActor func tileAccessoriesAcceptFileCopiesThroughVideoOnlyWhileReady() throws {
    let card = try accessoryCard()
    let video = try #require(card.video)
    let drop = AccessoryDrop()
    let board = drop.draggingPasteboard
    defer { board.releaseGlobally() }
    let urls = ["File One.txt", "Report.pdf"].map { FileManager.default.temporaryDirectory.appendingPathComponent($0) }
    #expect(board.writeObjects(urls as [NSURL]))
    #expect(card.registeredDraggedTypes.contains(.fileURL))
    #expect(video.registeredDraggedTypes.contains(.fileURL))
    var deliveries: [[URL]] = []
    card.onFiles = { deliveries.append($0) }
    #expect(card.draggingEntered(drop).isEmpty && !video.performDragOperation(drop))
    card.showReady(NativeWorkspaceShellTests.ReadySession(), present: false)
    #expect(video.draggingEntered(drop) == .copy)
    card.layoutSubtreeIfNeeded()
    let hint = try #require(card.subviews.compactMap { $0 as? NSTextField }.first {
        !$0.isHidden && $0.stringValue.contains("Drop files")
    })
    #expect(video.frame.contains(hint.frame))
    video.draggingExited(drop)
    #expect(hint.isHidden)
    drop.draggingSourceOperationMask = .move
    #expect(video.draggingEntered(drop).isEmpty && !video.performDragOperation(drop))
    drop.draggingSourceOperationMask = .copy
    #expect(video.draggingUpdated(drop) == .copy && !hint.isHidden)
    #expect(video.performDragOperation(drop) && hint.isHidden)
    card.isThumbnail = true
    card.hasLiveDesktop = true
    #expect(card.draggingEntered(drop) == .copy && card.performDragOperation(drop))
    #expect(card.draggingEntered(drop) == .copy)
    card.showEnded(.disconnected)
    #expect(hint.isHidden && !card.performDragOperation(drop))
    card.hasLiveDesktop = true
    board.clearContents()
    board.setString("https://example.invalid/document", forType: .URL)
    #expect(card.draggingEntered(drop).isEmpty && !video.performDragOperation(drop))
    #expect(deliveries == [urls, urls])
}

@Test @MainActor func tileAccessoriesOnlyInterceptClicksForTheTransferProfileLink() throws {
    let card = try accessoryCard(.moonlight)
    let host = NSView(frame: card.frame)
    host.addSubview(card)
    let video = try #require(card.video)
    let frame = video.frame
    var edits = 0
    card.onEditProfile = { edits += 1 }
    let progress = "Sending project files · 50%"
    card.showTransfer(progress)
    card.layoutSubtreeIfNeeded()
    let message = try #require(card.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == progress })
    func hitMessage() -> NSView? {
        let point = NSPoint(x: message.frame.midX, y: message.frame.midY)
        return card.hitTest(card.convert(point, to: host))
    }
    #expect(!message.isHidden && message.title.contains("50%"))
    #expect(video.frame == frame && video.frame.contains(message.frame))
    #expect(hitMessage() === video)
    let hint = "Add an SSH target in the profile to send files"
    card.showTransfer(hint, link: true)
    card.layoutSubtreeIfNeeded()
    #expect(hitMessage() === message && message.toolTip == hint)
    message.performClick(nil)
    #expect(edits == 1)
    card.isThumbnail = true
    card.frame.size = NSSize(width: 180, height: 120)
    card.layoutSubtreeIfNeeded()
    #expect(video.frame.contains(message.frame) && hitMessage() === message)
    card.showTransfer(progress)
    card.layoutSubtreeIfNeeded()
    #expect(hitMessage() === card)
    message.performClick(nil)
    #expect(edits == 1)
    card.showTransfer(nil)
    card.layoutSubtreeIfNeeded()
    #expect(message.isHidden && message.toolTip == nil)
}
#endif
