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

private func makeRouter(clipboardMode: WorkspaceConfig.Clipboard.Mode = .shared) -> NativeInputRouter {
    NativeInputRouter(
        zoom: NativeShortcut(modifiers: [.control, .option, .shift], key: keyZ),
        mac: NativeShortcut(modifiers: [.control, .option, .shift], key: keyM),
        clipboardMode: clipboardMode
    )
}

@Test func disabledClipboardLeavesPasteChordsToTheGuest() {
    let v: UInt16 = 0x09
    for modifier in [leftCommand, leftControl] {
        var router = makeRouter(clipboardMode: .disabled)
        _ = router.focus(desktop)
        _ = router.modifier(code: modifier, down: true)
        _ = router.modifier(code: leftShift, down: true)
        let effects = router.key(code: v, down: true)
        #expect(effects.contains(.key(desktop, v, down: true, repeat: false)))
        #expect(!effects.contains(.paste(desktop, terminal: true)))
        #expect(effects.contains(.key(desktop, modifier, down: true, repeat: false)))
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
