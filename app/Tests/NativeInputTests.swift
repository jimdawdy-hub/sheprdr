import Foundation
import Testing
@testable import SheprdrCompanion

private let desktop = DesktopInputTarget(id: "vm100", generation: 1, transport: .rdp)
private let moonlight = DesktopInputTarget(id: "omarchy", generation: 2, transport: .moonlight)
private let returnKey: UInt16 = 0x24
private let leftCommand: UInt16 = 0x37
private let leftShift: UInt16 = 0x38
private let rightShift: UInt16 = 0x3c
private let leftControl: UInt16 = 0x3b
private let leftOption: UInt16 = 0x3a
private let keyA: UInt16 = 0x00
private let keyM: UInt16 = 0x2e
private let keyQ: UInt16 = 0x0c
private let keyZ: UInt16 = 0x06

private func makeRouter() -> NativeInputRouter {
    NativeInputRouter(
        zoom: NativeShortcut(modifiers: [.control, .option, .shift], key: keyZ),
        mac: NativeShortcut(modifiers: [.control, .option, .shift], key: keyM)
    )
}

@Test func stopAllNamesTheSharedDesktopsOrShowsOff() {
    #expect(MediaCommand.stopAll.detail(microphone: nil, camera: nil, selected: "Office") == "Off")
    #expect(MediaCommand.stopAll.detail(microphone: "Office", camera: "Laptop", selected: nil) == "Office · Laptop")
    #expect(MediaCommand.stopAll.detail(microphone: "Office", camera: "Office", selected: nil) == "Office")
    #expect(MediaCommand.stopCamera.detail(microphone: "Office", camera: nil, selected: "PC") == "Off")
    #expect(MediaCommand.shareCamera.detail(microphone: nil, camera: "Laptop", selected: "PC") == "PC")
}

@Test func cameraShortcutsStayLocalAndStopHasPriority() {
    var router = makeRouter()
    let skipped = router.restoreMediaShortcuts([.shareCamera: "ctrl+cmd+b", .stopCamera: "ctrl+cmd+b",
                                                .selectCamera: "ctrl+cmd+e"])
    #expect(skipped == [.shareCamera])
    #expect(Set(router.mediaShortcuts.keys) == [.stopCamera, .selectCamera])
}

@Test func mediaShortcutsStayLocalEvenDuringGuestInputAndNeverReplaceExistingShortcuts() {
    for command in MediaCommand.allCases {
        var router = makeRouter()
        router.mediaShortcuts = [command: NativeShortcut(modifiers: [.control, .command], key: keyM)]
        _ = router.focus(desktop)
        _ = router.modifier(code: leftControl, down: true)
        _ = router.modifier(code: leftCommand, down: true)
        #expect(router.key(code: keyM, down: true) == [.media(command)])
        #expect(router.key(code: keyM, down: true, repeat: true).isEmpty)
        #expect(router.key(code: keyM, down: false).isEmpty)
        #expect(router.modifier(code: leftControl, down: false).isEmpty)
        #expect(router.modifier(code: leftCommand, down: false).isEmpty)
        router.mediaShortcuts = [command: router.zoom]
        _ = router.modifier(code: leftShift, down: true)
        _ = router.modifier(code: leftControl, down: true)
        _ = router.modifier(code: leftOption, down: true)
        #expect(router.key(code: keyZ, down: true) == [.zoom])
    }
}

@Test func microphoneKeybindingEditorRejectsCollisionsAndAllowsUnassignedKeys() throws {
    var router = makeRouter()
    try router.setMediaShortcuts([.share: "ctrl+cmd+m", .stop: "", .stopAll: "ctrl+cmd+shift+m"])
    let previous = router.mediaShortcuts
    #expect(previous.count == 2 && previous[.share]?.key == keyM)
    for reserved in ["ctrl+opt+shift+q", "ctrl+opt+shift+z", "cmd+1", "ctrl+cmd+p",
                     "cmd+v", "cmd+shift+v", "cmd+q", "ctrl+cmd+f", "nonsense"] {
        #expect(throws: (any Error).self) { try router.setMediaShortcuts([.select: reserved]) }
    }
    #expect(throws: (any Error).self) {
        try router.setMediaShortcuts([.share: "cmd+ctrl+m", .stop: "ctrl+cmd+m"])
    }
    #expect(router.mediaShortcuts == previous)
    try router.setMediaShortcuts([:])
    #expect(router.mediaShortcuts.isEmpty)
}

@Test func restoringMediaShortcutsKeepsStopAndReportsOnlyConflicts() {
    var router = makeRouter()
    let skipped = router.restoreMediaShortcuts([
        .share: "ctrl+opt+shift+z", .select: "nonsense",
        .stop: "ctrl+cmd+m", .stopAll: "ctrl+cmd+shift+m"
    ])
    #expect(Set(skipped) == [.share, .select])
    #expect(Set(router.mediaShortcuts.keys) == [.stop, .stopAll])
    let duplicate = router.restoreMediaShortcuts([.share: "ctrl+cmd+m", .stop: "cmd+ctrl+m"])
    #expect(duplicate == [.share])
    #expect(Set(router.mediaShortcuts.keys) == [.stop])
}

@Test func paletteChordNeverLeaksKeysOrModifiersToACapturedGuest() {
    let keyK: UInt16 = 0x28
    for target in [desktop, moonlight, nil] {
        var router = makeRouter()
        _ = router.focus(target)
        #expect(router.modifier(code: leftCommand, down: true).isEmpty)
        let effects = router.key(code: keyK, down: true)
        #expect(effects == [.palette])
        #expect(router.isConsumedKey(keyK))
        #expect(router.key(code: keyK, down: true, repeat: true).isEmpty)
        #expect(router.key(code: keyK, down: false).isEmpty)
        #expect(router.modifier(code: leftCommand, down: false).isEmpty)
    }
}

@Test func numberShortcutsSwapFocusWithoutForwardingTheChordToEitherDesktop() {
    let keys: [UInt16] = [0x12, 0x13, 0x14, 0x15, 0x17, 0x16, 0x1a, 0x1c, 0x19]
    for (index, code) in keys.enumerated() {
        var router = makeRouter()
        _ = router.focus(desktop)
        _ = router.modifier(code: leftCommand, down: true)
        let effects = router.key(code: code, down: true)
        #expect(effects == [.focusDesktop(index + 1)])
        #expect(router.focus(moonlight).isEmpty)
        #expect(router.key(code: code, down: true, repeat: true).isEmpty)
        #expect(router.key(code: code, down: false).isEmpty)
        #expect(router.modifier(code: leftCommand, down: false).isEmpty)
    }
}

@Test func disabledNumberShortcutsAndUnreservedDigitsReachTheGuest() {
    let defaults = makeRouter()
    let cases: [(UInt16, Bool)] = [(0x12, false), (0x19, false), (0x1d, true), (0x53, true)]
    for (code, enabled) in cases {
        var router = NativeInputRouter(zoom: defaults.zoom, mac: defaults.mac, numberShortcuts: enabled)
        _ = router.focus(moonlight)
        _ = router.modifier(code: leftCommand, down: true)
        #expect(router.key(code: code, down: true) == [
            .key(moonlight, leftCommand, down: true, repeat: false),
            .key(moonlight, code, down: true, repeat: false),
        ])
        #expect(router.key(code: code, down: false) == [.key(moonlight, code, down: false, repeat: false)])
        #expect(router.modifier(code: leftCommand, down: false) ==
            [.key(moonlight, leftCommand, down: false, repeat: false)])
    }
}

@Test func layoutAndPopOutShortcutsReleasePreviouslySentModifiersBeforeActing() {
    let shortcuts: [(UInt16, NativeInputEffect)] = [(0x05, .layout(0)), (0x04, .layout(1)),
                                                   (0x01, .layout(2)), (0x23, .popOut)]
    for (code, action) in shortcuts {
        var router = makeRouter()
        _ = router.focus(desktop)
        _ = router.modifier(code: leftCommand, down: true)
        _ = router.key(code: keyA, down: true)
        _ = router.key(code: keyA, down: false)
        _ = router.modifier(code: leftControl, down: true)
        let effects = router.key(code: code, down: true)
        #expect(effects == [.key(desktop, leftCommand, down: false, repeat: false), action])
        #expect(router.key(code: code, down: true, repeat: true).isEmpty)
        #expect(router.key(code: code, down: false).isEmpty)
        #expect(router.modifier(code: leftControl, down: false).isEmpty)
        #expect(router.modifier(code: leftCommand, down: false).isEmpty)
    }
}

@Test func customBindingsAndLayoutTranslatedPasteTakePriorityOverWorkspaceShortcuts() {
    let keyK: UInt16 = 0x28
    let keyOne: UInt16 = 0x12
    var custom = NativeInputRouter(zoom: .init(modifiers: [.command], key: keyK),
                                   mac: .init(modifiers: [.command], key: keyOne))
    _ = custom.focus(desktop)
    _ = custom.modifier(code: leftCommand, down: true)
    #expect(custom.key(code: keyK, down: true) == [.zoom])
    _ = custom.key(code: keyK, down: false)
    #expect(custom.key(code: keyOne, down: true) == [.mac])
    for code in [keyK, keyOne] {
        var router = makeRouter()
        _ = router.modifier(code: leftCommand, down: true)
        #expect(router.key(code: code, down: true, pasteKey: true).isEmpty)
        #expect(!router.isConsumedKey(code))
        _ = router.focus(moonlight)
        #expect(router.key(code: code, down: true, pasteKey: true) == [.paste(moonlight)])
        #expect(router.key(code: code, down: false).isEmpty)
        #expect(router.modifier(code: leftCommand, down: false).isEmpty)
    }
}

@Test func macPasteUsesOnlyTheFocusedConnectionAndSwallowsTheChord() {
    var router = makeRouter()
    let v: UInt16 = 0x09
    _ = router.modifier(code: leftCommand, down: true)
    #expect(router.key(code: v, down: true).isEmpty)
    #expect(!router.isConsumedKey(v))
    _ = router.focus(desktop)
    #expect(router.key(code: v, down: true) == [.paste(desktop)])
    #expect(router.key(code: v, down: true, repeat: true).isEmpty)
    _ = router.focus(moonlight)
    #expect(router.key(code: v, down: false).isEmpty)
    #expect(router.modifier(code: leftCommand, down: false).isEmpty)
    _ = router.modifier(code: leftCommand, down: true)
    #expect(router.key(code: v, down: true) == [.paste(moonlight)])
    _ = router.key(code: v, down: false)
    _ = router.modifier(code: leftShift, down: true)
    #expect(router.key(code: v, down: true) == [.paste(moonlight, terminal: true)])
    _ = router.key(code: v, down: false)
    _ = router.modifier(code: leftShift, down: false)
    #expect(router.key(code: keyA, down: true, pasteKey: true) == [.paste(moonlight)])
}

@Test func nativePointerExcludesLetterboxAndUsesGuestPixels() throws {
    let image = try #require(DesktopFittedImage(
        view: CGRect(x: 10, y: 20, width: 400, height: 400),
        pixelWidth: 1600, pixelHeight: 800
    ))
    #expect(image.rect == CGRect(x: 10, y: 120, width: 400, height: 200))
    #expect(image.pixel(at: CGPoint(x: 9, y: 120), flipped: true) == nil)
    #expect(image.pixel(at: CGPoint(x: 210, y: 119), flipped: true) == nil)
    #expect(image.pixel(at: CGPoint(x: 210, y: 320), flipped: true) == nil)
    #expect(image.pixel(at: CGPoint(x: 410, y: 319), flipped: true) == nil)
    #expect(image.pixel(at: CGPoint(x: 10, y: 120), flipped: true) == GuestPixel(x: 0, y: 0))
    #expect(image.pixel(at: CGPoint(x: 409.99, y: 319.99), flipped: true) == GuestPixel(x: 1599, y: 799))
    #expect(image.pixel(at: CGPoint(x: 210, y: 270), flipped: false) == GuestPixel(x: 800, y: 200))
}

@Test func nativeInputPreservesOmarchyBrowserAndStandaloneSuper() {
    var router = makeRouter()
    #expect(router.focus(moonlight).isEmpty)
    #expect(router.modifier(code: leftCommand, down: true).isEmpty)
    #expect(router.modifier(code: leftCommand, down: false) == [
        .key(moonlight, leftCommand, down: true, repeat: false),
        .key(moonlight, leftCommand, down: false, repeat: false),
    ])
    #expect(router.modifier(code: leftCommand, down: true).isEmpty)
    #expect(router.modifier(code: rightShift, down: true).isEmpty)
    #expect(router.key(code: returnKey, down: true) == [
        .key(moonlight, leftCommand, down: true, repeat: false),
        .key(moonlight, rightShift, down: true, repeat: false),
        .key(moonlight, returnKey, down: true, repeat: false),
    ])
    #expect(router.key(code: returnKey, down: false) == [
        .key(moonlight, returnKey, down: false, repeat: false),
    ])
}

@Test func nativeHostShortcutConsumesDownRepeatAndUp() {
    var router = makeRouter()
    _ = router.focus(desktop)
    for modifier in [leftControl, leftOption, rightShift] {
        #expect(router.modifier(code: modifier, down: true).isEmpty)
    }
    #expect(router.key(code: keyZ, down: true) == [.zoom])
    #expect(router.key(code: keyZ, down: true, repeat: true).isEmpty)
    #expect(router.key(code: keyZ, down: false).isEmpty)
    for modifier in [rightShift, leftOption, leftControl] {
        #expect(router.modifier(code: modifier, down: false).isEmpty)
    }
    #expect(router.key(code: keyA, down: true) == [.key(desktop, keyA, down: true, repeat: false)])
}

@Test func nativeMoonlightDisconnectPreservesTheReservedChord() {
    var router = makeRouter()
    _ = router.focus(moonlight)
    for modifier in [leftShift, leftControl, leftOption] {
        _ = router.modifier(code: modifier, down: true)
    }
    #expect(router.key(code: keyQ, down: true) == [.disconnect(moonlight)])
    #expect(router.key(code: keyQ, down: true, repeat: true).isEmpty)
    #expect(router.key(code: keyQ, down: false).isEmpty)
}

@Test func nativeInputReleasesPressedKeysAndButtonsOnFocusChange() {
    var router = makeRouter()
    _ = router.focus(desktop)
    let position = GuestPixel(x: 40, y: 20)
    _ = router.modifier(code: leftShift, down: true)
    #expect(router.pointer(target: desktop, event: .button(.left, down: true, at: position)) == [
        .key(desktop, leftShift, down: true, repeat: false),
        .pointer(desktop, .button(.left, down: true, at: position)),
    ])
    #expect(router.key(code: keyA, down: true) == [.key(desktop, keyA, down: true, repeat: false)])
    #expect(router.key(code: keyA, down: true, repeat: true) == [.key(desktop, keyA, down: true, repeat: true)])
    #expect(router.focus(moonlight) == [
        .pointer(desktop, .button(.left, down: false, at: position)),
        .key(desktop, keyA, down: false, repeat: false),
        .key(desktop, leftShift, down: false, repeat: false),
    ])
    #expect(router.key(code: keyA, down: true, repeat: true).isEmpty)
    #expect(router.key(code: keyA, down: false).isEmpty)
    #expect(router.modifier(code: leftShift, down: false).isEmpty)
    #expect(router.pointer(target: desktop, event: .wheel(vertical: 1, horizontal: 0, at: position)).isEmpty)
}

@Test func nativeHostShortcutBalancesPreviouslyForwardedModifier() {
    var router = makeRouter()
    _ = router.focus(desktop)
    _ = router.modifier(code: leftControl, down: true)
    #expect(router.key(code: keyA, down: true) == [
        .key(desktop, leftControl, down: true, repeat: false),
        .key(desktop, keyA, down: true, repeat: false),
    ])
    _ = router.key(code: keyA, down: false)
    _ = router.modifier(code: leftOption, down: true)
    _ = router.modifier(code: rightShift, down: true)
    #expect(router.key(code: keyM, down: true) == [
        .key(desktop, leftControl, down: false, repeat: false),
        .mac,
    ])
    #expect(router.modifier(code: leftControl, down: false).isEmpty)
    #expect(router.key(code: keyM, down: false).isEmpty)
}

@Test func nativeShiftClickAcquiresTheModifierOnTheNewTile() {
    var router = makeRouter()
    _ = router.focus(desktop)
    _ = router.modifier(code: rightShift, down: true)
    #expect(router.focus(moonlight).isEmpty)
    let click = GuestPointerEvent.button(.left, down: true, at: GuestPixel(x: 10, y: 20))
    #expect(router.pointer(target: moonlight, event: click) == [
        .key(moonlight, rightShift, down: true, repeat: false),
        .pointer(moonlight, click),
    ])
}
