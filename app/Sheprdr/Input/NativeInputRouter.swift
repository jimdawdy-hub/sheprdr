import Foundation

struct DesktopInputTarget: Equatable {
    let id: String
    let generation: UInt64
    let transport: Transport

    enum Transport { case rdp, moonlight }
}

struct GuestPixel: Equatable {
    let x: Int
    let y: Int
}

struct DesktopFittedImage {
    let rect: CGRect
    private let pixelWidth: Int
    private let pixelHeight: Int

    init?(view: CGRect, pixelWidth: Int, pixelHeight: Int) {
        guard view.width > 0, view.height > 0,
              view.minX.isFinite, view.minY.isFinite, view.maxX.isFinite, view.maxY.isFinite,
              (1...Int(UInt16.max)).contains(pixelWidth), (1...Int(UInt16.max)).contains(pixelHeight) else {
            return nil
        }
        let scale = min(view.width / CGFloat(pixelWidth), view.height / CGFloat(pixelHeight))
        let width = CGFloat(pixelWidth) * scale
        let height = CGFloat(pixelHeight) * scale
        guard width > 0 && height > 0 else { return nil }
        self.rect = CGRect(x: view.midX - width / 2, y: view.midY - height / 2, width: width, height: height)
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }

    func pixel(at point: CGPoint, flipped: Bool) -> GuestPixel? {
        guard point.x >= rect.minX, point.x < rect.maxX, point.y >= rect.minY, point.y < rect.maxY else {
            return nil
        }
        let x = Int((point.x - rect.minX) / rect.width * CGFloat(pixelWidth))
        let yOffset = flipped ? point.y - rect.minY : rect.maxY - point.y
        let y = Int(yOffset / rect.height * CGFloat(pixelHeight))
        return GuestPixel(x: min(x, pixelWidth - 1), y: min(y, pixelHeight - 1))
    }
}

enum NativeModifier: Hashable {
    case command, control, option, shift

    init?(code: UInt16) {
        switch code {
        case 0x36, 0x37: self = .command
        case 0x3b, 0x3e: self = .control
        case 0x3a, 0x3d: self = .option
        case 0x38, 0x3c: self = .shift
        default: return nil
        }
    }
}

struct NativeShortcut: Equatable {
    let modifiers: Set<NativeModifier>
    let key: UInt16
}

enum GuestButton: Int, Hashable {
    case left, middle, right
}

enum GuestPointerEvent: Equatable {
    case button(GuestButton, down: Bool, at: GuestPixel)
    case move(GuestPixel)
    case wheel(vertical: Int, horizontal: Int, at: GuestPixel)
}

enum MediaCommand: String, CaseIterable {
    case share = "Share Microphone"
    case stop = "Stop Sharing Microphone"
    case stopAll = "Stop All Media Sharing"
    case select = "Select Microphone"
    case shareCamera = "Share Camera"
    case stopCamera = "Stop Sharing Camera"
    case selectCamera = "Select Camera"

    func detail(microphone: String?, camera: String?, selected: String?) -> String {
        switch self {
        case .stop: return microphone ?? "Off"
        case .stopCamera: return camera ?? "Off"
        case .stopAll:
            if let microphone, let camera, microphone != camera { return microphone + " · " + camera }
            return microphone ?? camera ?? "Off"
        default: return selected ?? "Off"
        }
    }
}

enum NativeInputEffect: Equatable {
    case paste(DesktopInputTarget, terminal: Bool = false)
    case palette
    case focusDesktop(Int)
    case layout(Int)
    case popOut
    case zoom
    case mac
    case disconnect(DesktopInputTarget)
    case media(MediaCommand)
    case key(DesktopInputTarget, UInt16, down: Bool, repeat: Bool)
    case pointer(DesktopInputTarget, GuestPointerEvent)
}

struct NativeInputRouter {
    let zoom: NativeShortcut
    let mac: NativeShortcut
    let numberShortcuts: Bool
    var mediaShortcuts: [MediaCommand: NativeShortcut] = [:]

    static let moonlightDisconnect = NativeShortcut(modifiers: [.shift, .control, .option], key: 0x0c)

    private(set) var target: DesktopInputTarget?
    private var physicalModifiers: Set<UInt16> = []
    private var consumedModifiers: Set<UInt16> = []
    private var consumedKeys: Set<UInt16> = []
    private var sentKeys: Set<UInt16> = []
    private var sentButtons: Set<GuestButton> = []
    private var lastPixel: GuestPixel?

    init(zoom: NativeShortcut, mac: NativeShortcut, numberShortcuts: Bool = true) {
        self.zoom = zoom
        self.mac = mac
        self.numberShortcuts = numberShortcuts
    }

    mutating func setMediaShortcuts(_ values: [MediaCommand: String]) throws {
        var updated = NativeInputRouter(zoom: zoom, mac: mac, numberShortcuts: numberShortcuts)
        for command in MediaCommand.allCases {
            try updated.bindMedia(command, to: values[command])
        }
        mediaShortcuts = updated.mediaShortcuts
    }

    // A configuration edited outside Settings can conflict with saved local
    // shortcuts. Preserve the usable ones, giving Stop priority over Share.
    mutating func restoreMediaShortcuts(_ values: [MediaCommand: String]) -> [MediaCommand] {
        mediaShortcuts.removeAll()
        var skipped: [MediaCommand] = []
        for command in [MediaCommand.stopAll, .stop, .stopCamera, .share, .shareCamera, .select, .selectCamera] {
            do { try bindMedia(command, to: values[command]) }
            catch { skipped.append(command) }
        }
        return skipped
    }

    private mutating func bindMedia(_ command: MediaCommand, to value: String?) throws {
        struct Conflict: LocalizedError {
            let shortcut: String
            var errorDescription: String? { "\(shortcut) is already assigned. Choose a different shortcut." }
        }
        guard let value, !value.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let key = try WorkspaceConfig.Hotkey(value, field: command.rawValue)
        guard let shortcut = NativeKeyboard.shortcut(from: key),
              shortcut != Self.moonlightDisconnect,
              !["cmd+q", "cmd+v", "shift+cmd+v", "ctrl+cmd+f"].contains(key.displayString),
              hostAction(shortcut, pasteKey: false) == nil else {
            throw Conflict(shortcut: key.displayString)
        }
        mediaShortcuts[command] = shortcut
    }

    mutating func focus(_ target: DesktopInputTarget?) -> [NativeInputEffect] {
        guard self.target != target else { return [] }
        let suppressed = consumedKeys
        let held = physicalModifiers
        let release = deactivate()
        consumedKeys = suppressed
        physicalModifiers = held
        // A still-held modifier accompanies a new gesture in the new tile.
        // Its release alone must not generate a tap there.
        consumedModifiers = held
        self.target = target
        return release
    }

    mutating func deactivate() -> [NativeInputEffect] {
        let release = self.target.map(releases) ?? []
        target = nil
        physicalModifiers.removeAll()
        consumedModifiers.removeAll()
        consumedKeys.removeAll()
        sentKeys.removeAll()
        sentButtons.removeAll()
        lastPixel = nil
        return release
    }

    func isModifierHeld(_ code: UInt16) -> Bool {
        physicalModifiers.contains(code)
    }

    func isConsumedKey(_ code: UInt16) -> Bool { consumedKeys.contains(code) }

    mutating func modifier(code: UInt16, down: Bool) -> [NativeInputEffect] {
        guard NativeModifier(code: code) != nil else { return [] }
        if down {
            physicalModifiers.insert(code)
            return []
        }
        guard physicalModifiers.remove(code) != nil else { return [] }
        let consumed = consumedModifiers.remove(code) != nil
        guard let target else { return [] }
        if sentKeys.remove(code) != nil {
            return [.key(target, code, down: false, repeat: false)]
        }
        if consumed { return [] }
        // A modifier used by itself, such as Omarchy Super, still reaches the guest.
        return [.key(target, code, down: true, repeat: false), .key(target, code, down: false, repeat: false)]
    }

    mutating func key(code: UInt16, down: Bool, repeat repeated: Bool = false, pasteKey: Bool? = nil) -> [NativeInputEffect] {
        if !down {
            if consumedKeys.remove(code) != nil { return [] }
            guard let target, sentKeys.remove(code) != nil else { return [] }
            return [.key(target, code, down: false, repeat: false)]
        }
        guard !consumedKeys.contains(code) else { return [] }
        if repeated {
            guard let target, sentKeys.contains(code) else { return [] }
            return [.key(target, code, down: true, repeat: true)]
        }
        guard !sentKeys.contains(code) else { return [] }

        let shortcut = NativeShortcut(modifiers: Set(physicalModifiers.compactMap(NativeModifier.init(code:))), key: code)
        if let action = hostAction(shortcut, pasteKey: pasteKey ?? (code == 0x09)) {
            consumedKeys.insert(code)
            consumedModifiers.formUnion(physicalModifiers)
            var effects: [NativeInputEffect] = []
            if let target {
                for modifier in physicalModifiers.sorted() where sentKeys.remove(modifier) != nil {
                    effects.append(.key(target, modifier, down: false, repeat: false))
                }
            }
            effects.append(action)
            return effects
        }
        guard let target else { return [] }
        let modifiers = flushModifiers(to: target)
        sentKeys.insert(code)
        return modifiers + [.key(target, code, down: true, repeat: false)]
    }

    mutating func pointer(target: DesktopInputTarget, event: GuestPointerEvent) -> [NativeInputEffect] {
        guard target == self.target else { return [] }
        switch event {
        case let .button(button, down, pixel):
            if down {
                guard sentButtons.insert(button).inserted else { return [] }
                lastPixel = pixel
                return flushModifiers(to: target) + [.pointer(target, event)]
            }
            guard sentButtons.remove(button) != nil else { return [] }
            lastPixel = pixel
            return [.pointer(target, event)]
        case let .move(pixel):
            lastPixel = pixel
            let modifiers = sentButtons.isEmpty ? [] : flushModifiers(to: target)
            return modifiers + [.pointer(target, event)]
        case let .wheel(vertical, horizontal, pixel):
            guard vertical != 0 || horizontal != 0 else { return [] }
            lastPixel = pixel
            return flushModifiers(to: target) + [.pointer(target, event)]
        }
    }

    private func hostAction(_ shortcut: NativeShortcut, pasteKey: Bool) -> NativeInputEffect? {
        if let target, target.transport == .moonlight, shortcut == Self.moonlightDisconnect {
            return .disconnect(target)
        }
        if shortcut == zoom { return .zoom }
        if shortcut == mac { return .mac }
        if pasteKey {
            if shortcut.modifiers == [.command] { return target.map { .paste($0) } }
            if shortcut.modifiers == [.command, .shift] { return target.map { .paste($0, terminal: true) } }
        }
        if shortcut.modifiers == [.command] {
            if shortcut.key == 0x28 { return .palette }
            // Top-row digits use ASCII virtual keys. Leave the numeric keypad to the guest.
            if numberShortcuts, let digit = NativeKeyboard.virtualKey(for: shortcut.key), (0x31...0x39).contains(digit) {
                return .focusDesktop(Int(digit - 0x30))
            }
        }
        if shortcut.modifiers == [.control, .command] {
            switch shortcut.key {
            case 0x05: return .layout(0) // G
            case 0x04: return .layout(1) // H
            case 0x01: return .layout(2) // S
            case 0x23: return .popOut    // P
            default: break
            }
        }
        if let command = mediaShortcuts.first(where: { $0.value == shortcut })?.key {
            return .media(command)
        }
        return nil
    }

    private mutating func flushModifiers(to target: DesktopInputTarget) -> [NativeInputEffect] {
        var effects: [NativeInputEffect] = []
        for modifier in physicalModifiers.sorted() where sentKeys.insert(modifier).inserted {
            effects.append(.key(target, modifier, down: true, repeat: false))
        }
        return effects
    }

    private func releases(to target: DesktopInputTarget) -> [NativeInputEffect] {
        let buttons: [NativeInputEffect] = lastPixel.map { pixel in
            sentButtons.sorted { $0.rawValue < $1.rawValue }.map {
                .pointer(target, .button($0, down: false, at: pixel))
            }
        } ?? []
        let keys = sentKeys.sorted()
        let modifiersLast = keys.filter { NativeModifier(code: $0) == nil } + keys.filter { NativeModifier(code: $0) != nil }
        return buttons + modifiersLast.map { .key(target, $0, down: false, repeat: false) }
    }
}
