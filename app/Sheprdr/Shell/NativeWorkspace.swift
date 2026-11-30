#if canImport(CSheprdrRDP)
import AppKit
import Security

@MainActor
final class NativeWorkspace: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let config: WorkspaceConfig
    private let container = NSView()
    private let rosterStatus = NSTextField(labelWithString: "Connecting to Cotal…")
    private var router: NativeInputRouter
    private var cards: [NativeTileCard] = []
    private var sessions: [String: any NativeDesktopSession] = [:]
    private var connecting: [String: Task<Void, Never>] = [:]
    private var selected: Int?
    private var zoomed: Int?
    private var generation: UInt64 = 0
    private var window: NSWindow?
    private var grid: NSGridView?
    private var frames: Timer?
    private var nextFrameSample: TimeInterval? =
        ProcessInfo.processInfo.environment["SHEPRDR_FRAME_STATS"] == "1" ? 0 : nil
    private var frameSampling: Task<Void, Never>?
    private var keyboardMonitor: Any?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var rosterStream: CotalRosterStream
    private var watch: CotalWatch?
    private var clipboard: NativeClipboardController?

    init(config: WorkspaceConfig) throws {
        guard let zoom = NativeKeyboard.shortcut(from: config.window.zoomHotkey),
              let mac = NativeKeyboard.shortcut(from: config.window.macHotkey) else {
            throw CompanionLaunchError.invalidConfig
        }
        self.config = config
        self.router = NativeInputRouter(zoom: zoom, mac: mac)
        self.rosterStream = CotalRosterStream(space: config.cotal.space)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1080, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        window.title = "Sheprdr"
        window.minSize = CGSize(width: 760, height: 530)
        window.delegate = self
        window.acceptsMouseMovedEvents = true
        self.window = window

        cards = config.tiles.enumerated().map { index, tile in
            let card = NativeTileCard(tile: tile)
            card.primary.target = self
            card.primary.action = tile.kind == .macAnchor ? #selector(selectCard(_:)) : #selector(connectCard(_:))
            card.primary.tag = index
            card.focusButton.target = self
            card.focusButton.action = #selector(selectCard(_:))
            card.focusButton.tag = index
            card.sendClipboard.target = self
            card.sendClipboard.action = #selector(sendClipboard(_:))
            card.sendClipboard.tag = index
            card.video?.onPointer = { [weak self] event in self?.point(at: index, event: event) }
            return card
        }
        let root = NSStackView(views: [rosterStatus, container])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 8
        root.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        rosterStatus.setContentHuggingPriority(.required, for: .vertical)
        window.contentView = root
        container.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -24).isActive = true
        layoutGrid()
        monitorInput()
        startRoster()
        clipboard = NativeClipboardController(config: config) { [weak self] status in
            guard let target = status.target,
                  let card = self?.cards.first(where: { $0.tile.id == target }) else { return }
            card.updateClipboard(state: status.state)
        }
        clipboard?.start()
        frames = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshFrames() }
        }
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        clearInput()
        clipboard?.stop()
        frames?.invalidate()
        frameSampling?.cancel()
        watch?.stop()
        for connection in connecting.values { connection.cancel() }
        if let keyboardMonitor { NSEvent.removeMonitor(keyboardMonitor) }
        for observer in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        for connection in sessions.values { connection.disconnect() }
    }

    func windowDidResignKey(_ notification: Notification) { clearInput() }
    func applicationDidResignActive(_ notification: Notification) { clearInput() }

    private func layoutGrid() {
        for card in cards { card.removeFromSuperview() }
        grid?.removeFromSuperview()
        var rows: [[NSView]] = []
        if let zoomed {
            rows = [[cards[zoomed]]]
        } else {
            for index in stride(from: 0, to: cards.count, by: 2) {
                let right: NSView = index + 1 < cards.count ? cards[index + 1] : NSView()
                rows.append([cards[index], right])
            }
        }
        let grid = NSGridView(views: rows)
        grid.xPlacement = .fill
        grid.yPlacement = .fill
        grid.columnSpacing = 10
        grid.rowSpacing = 10
        grid.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(grid)
        var constraints = [
            grid.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            grid.topAnchor.constraint(equalTo: container.topAnchor),
            grid.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ]
        if zoomed == nil, cards.count >= 2 {
            constraints.append(cards[0].widthAnchor.constraint(equalTo: cards[1].widthAnchor))
        }
        if zoomed == nil, cards.count > 2 {
            for index in 2..<cards.count {
                constraints.append(cards[index].widthAnchor.constraint(equalTo: cards[index % 2].widthAnchor))
                constraints.append(cards[index].heightAnchor.constraint(equalTo: cards[index % 2].heightAnchor))
            }
        }
        NSLayoutConstraint.activate(constraints)
        self.grid = grid
    }

    private func monitorInput() {
        keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp]) { [weak self] event in
            let handled = MainActor.assumeIsolated { self?.keyboard(event) ?? false }
            return handled ? nil : event
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            let observer = NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.clearInput() }
            }
            workspaceObservers.append(observer)
        }
    }

    private func keyboard(_ event: NSEvent) -> Bool {
        guard let window, window.isKeyWindow, window.attachedSheet == nil, event.window === window else { return false }
        let captured = router.target != nil || router.isConsumedKey(event.keyCode)
        let effects: [NativeInputEffect]
        if event.type == .flagsChanged {
            if event.keyCode == 0x39, let target = router.target {
                if target.transport == .moonlight, let connection = sessions[target.id] {
                    connection.key(event.keyCode, down: true, repeated: false)
                    connection.key(event.keyCode, down: false, repeated: false)
                } else {
                    sessions[target.id]?.synchronizeKeys(capsLock: event.modifierFlags.contains(.capsLock))
                }
                return true
            }
            guard let family = NativeModifier(code: event.keyCode) else { return false }
            effects = router.modifier(code: event.keyCode, down: modifierIsDown(event, family: family))
        } else {
            let keyDown = event.type == .keyDown
            effects = router.key(code: event.keyCode, down: keyDown, repeat: keyDown && event.isARepeat)
        }
        apply(effects)
        return captured || !effects.isEmpty
    }

    private func modifierIsDown(_ event: NSEvent, family: NativeModifier) -> Bool {
        let familyFlag: NSEvent.ModifierFlags
        let left: (UInt16, UInt)
        let right: (UInt16, UInt)
        switch family {
        case .shift: (familyFlag, left, right) = (.shift, (0x38, 0x02), (0x3c, 0x04))
        case .control: (familyFlag, left, right) = (.control, (0x3b, 0x01), (0x3e, 0x2000))
        case .option: (familyFlag, left, right) = (.option, (0x3a, 0x20), (0x3d, 0x40))
        case .command: (familyFlag, left, right) = (.command, (0x37, 0x08), (0x36, 0x10))
        }
        guard event.modifierFlags.contains(familyFlag) else { return false }
        let flags = event.modifierFlags.rawValue
        if flags & (left.1 | right.1) != 0 {
            return flags & (event.keyCode == left.0 ? left.1 : right.1) != 0
        }
        return !router.isModifierHeld(event.keyCode)
    }

    private func clearInput() {
        apply(router.deactivate())
        clipboard?.setFocus(nil)
    }

    private func apply(_ effects: [NativeInputEffect]) {
        for effect in effects {
            switch effect {
            case .zoom:
                zoomed = zoomed == nil ? selected : nil
                layoutGrid()
            case .mac:
                if let mac = config.tiles.firstIndex(where: { $0.kind == .macAnchor }) { select(mac) }
            case let .disconnect(target):
                disconnect(target.id)
            case let .key(target, code, down, repeatKey):
                guard let session = sessions[target.id], session.target == target else { continue }
                session.key(code, down: down, repeated: repeatKey)
            case let .pointer(target, event):
                guard let session = sessions[target.id], session.target == target else { continue }
                session.pointer(event)
            }
        }
    }

    private func select(_ index: Int) {
        let card = cards[index]
        if card.tile.kind == .macAnchor {
            selected = nil
            apply(router.focus(nil))
            if zoomed != nil {
                zoomed = nil
                layoutGrid()
            }
        } else {
            selected = index
            let session = sessions[card.tile.id]
            let target = session.flatMap { $0.status == .ready && card.video?.hasFrame == true ? $0.target : nil }
            let changed = router.target != target
            apply(router.focus(target))
            if changed, target != nil {
                session?.synchronizeKeys(capsLock: NSEvent.modifierFlags.contains(.capsLock))
            }
        }
        clipboard?.setFocus(router.target?.id)
        for (position, card) in cards.enumerated() { card.selected = position == selected }
    }

    @objc private func selectCard(_ sender: NSButton) { select(sender.tag) }

    @objc private func sendClipboard(_ sender: NSButton) {
        let card = cards[sender.tag]
        guard card.hasLiveDesktop, card.clipboardConnected else { return }
        clipboard?.sendCurrent(to: card.tile.id)
    }

    private func point(at index: Int, event: GuestPointerEvent) {
        if case .button(_, down: true, at: _) = event { select(index) }
        guard let target = sessions[cards[index].tile.id]?.target else { return }
        apply(router.pointer(target: target, event: event))
    }

    @objc private func connectCard(_ sender: NSButton) {
        let card = cards[sender.tag]
        let tile = card.tile
        if connecting[tile.id] != nil || sessions[tile.id].map({ $0.status == .ready || $0.status == .connecting }) == true {
            disconnect(tile.id)
            return
        }
        clearInput()
        if tile.kind == .moonlight {
            connectMoonlight(card)
            return
        }
        guard tile.kind == .rdp else { return }
        let credentials = rdpCredentials(for: tile)
        guard let credentials else { return }
        generation += 1
        let connection = RDPDesktopSession(
            tile: tile, generation: generation, username: credentials.username, password: credentials.password
        )
        sessions[tile.id] = connection
        card.status.stringValue = connection == nil ? "Unable to start connection." : "Connecting…"
    }

    private func disconnect(_ id: String) {
        if router.target?.id == id { clearInput() }
        connecting.removeValue(forKey: id)?.cancel()
        sessions.removeValue(forKey: id)?.disconnect()
        if let card = cards.first(where: { $0.tile.id == id }) {
            card.video?.clearFrame()
            card.hasLiveDesktop = false
            card.status.stringValue = "Disconnected."
            card.primary.title = "Connect"
        }
    }

    private func refreshFrames() {
        for card in cards {
            guard let session = sessions[card.tile.id] else { continue }
            switch session.status {
            case .connecting:
                card.hasLiveDesktop = false
                card.status.stringValue = "Connecting…"
                card.primary.title = "Cancel"
            case .ready:
                if let video = card.video { session.present(in: video) }
                card.hasLiveDesktop = card.video?.hasFrame == true
                card.status.stringValue = card.hasLiveDesktop ? "Connected" : "Waiting for desktop image…"
                card.primary.title = "Disconnect"
            case .disconnected, .failed:
                if router.target == session.target { clearInput() }
                card.video?.clearFrame()
                card.hasLiveDesktop = false
                card.primary.title = "Reconnect"
                if case let .failed(message) = session.status {
                    card.status.stringValue = message
                } else {
                    card.status.stringValue = "Disconnected."
                }
            }
        }
        scheduleFrameSample()
    }

    private func scheduleFrameSample() {
        guard let nextFrameSample, frameSampling == nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= nextFrameSample else { return }
        self.nextFrameSample = now + 1
        frameSampling = Task { [weak self] in
            guard let self else { return }
            defer { frameSampling = nil }
            let encoder = JSONEncoder()
            for card in cards {
                guard !Task.isCancelled else { return }
                guard let video = card.video, let session = sessions[card.tile.id], session.status == .ready else { continue }
                let target = session.target
                guard let sample = await video.frameSample(for: target),
                      !Task.isCancelled, sessions[target.id]?.target == target,
                      sessions[target.id]?.status == .ready, var data = try? encoder.encode(sample) else { continue }
                data.append(0x0a)
                try? FileHandle.standardError.write(contentsOf: data)
            }
        }
    }

    private func connectMoonlight(_ card: NativeTileCard) {
        let tile = card.tile
        guard let host = tile.host else { return }
        let otherStream = sessions.values.contains {
            $0.target.transport == .moonlight && ($0.status == .connecting || $0.status == .ready)
        }
        guard !otherStream && connecting.isEmpty else {
            card.status.stringValue = "Disconnect the other Moonlight stream first."
            return
        }
        generation += 1
        let generation = generation
        sessions.removeValue(forKey: tile.id)?.disconnect()
        card.primary.title = "Cancel"
        card.status.stringValue = "Connecting to Sunshine…"
        connecting[tile.id] = Task { [weak self] in
            do {
                let pairing: SunshinePairing
                if let saved = try SunshinePairing.load(host: host) {
                    pairing = saved
                } else {
                    let pin = String(format: "%04d", Int.random(in: 0...9999))
                    card.status.stringValue = "Enter PIN \(pin) in Sunshine."
                    pairing = try await SunshineClient.pair(host: host, pin: pin)
                    try Task.checkCancellation()
                    try pairing.save(host: host)
                }
                card.status.stringValue = "Preparing desktop stream…"
                let prepared = try await SunshineClient.prepare(tile: tile, pairing: pairing)
                try Task.checkCancellation()
                guard let desktop = MoonlightDesktopSession(tile: tile, prepared: prepared, generation: generation) else {
                    throw SunshineControlError.connectionUnavailable
                }
                self?.sessions[tile.id] = desktop
                self?.connecting[tile.id] = nil
            } catch {
                guard !Task.isCancelled else { return }
                self?.connecting[tile.id] = nil
                card.primary.title = "Reconnect"
                card.status.stringValue = error.localizedDescription
            }
        }
    }

    private func rdpCredentials(for tile: WorkspaceConfig.Tile) -> (username: String?, password: String?)? {
        if let username = tile.username, let password = RDPCredentials.password(for: tile, username: username) {
            return (username, password)
        }
        let username = NSTextField(string: tile.username ?? "")
        username.placeholderString = "User name"
        let password = NSSecureTextField()
        password.placeholderString = "Password"
        let remember = NSButton(checkboxWithTitle: "Save in Keychain", target: nil, action: nil)
        let fields = NSStackView(views: [username, password, remember])
        fields.orientation = .vertical
        fields.alignment = .leading
        fields.frame = CGRect(x: 0, y: 0, width: 310, height: 100)
        username.widthAnchor.constraint(equalTo: fields.widthAnchor).isActive = true
        password.widthAnchor.constraint(equalTo: fields.widthAnchor).isActive = true
        let alert = NSAlert()
        alert.messageText = "Connect to \(tile.label)"
        alert.informativeText = "Leave the password empty to sign in on the guest desktop."
        alert.accessoryView = fields
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let login = username.stringValue.isEmpty ? nil : username.stringValue
        let secret = password.stringValue.isEmpty ? nil : password.stringValue
        if remember.state == .on, let login, let secret, RDPCredentials.save(secret, for: tile, username: login) != errSecSuccess {
            let failure = NSAlert()
            failure.messageText = "Could not save the RDP password in Keychain."
            failure.addButton(withTitle: "Continue")
            failure.runModal()
        }
        return (login, secret)
    }

    private func startRoster() {
        let observer = CotalWatch(executable: config.cotal.executable, space: config.cotal.space, onOutput: { [weak self] bytes in
            guard let self else { return }
            let previous = rosterStream.roster
            rosterStream.append(bytes)
            if rosterStream.roster.availability == .current { watch?.receivedConnectedSnapshot() }
            if rosterStream.roster != previous { renderRoster() }
        }, onUnavailable: { [weak self] in
            guard let self else { return }
            rosterStream.disconnected()
            renderRoster()
        })
        watch = observer
        observer.start()
    }

    private func renderRoster() {
        let roster = rosterStream.roster
        switch roster.availability {
        case .loading: rosterStatus.stringValue = "Connecting to Cotal…"
        case .current: rosterStatus.stringValue = roster.agents.isEmpty ? "Cotal roster is empty." : "Cotal"
        case .stale: rosterStatus.stringValue = roster.agents.isEmpty ? "Cotal roster unavailable." : "Cotal roster is stale."
        }

        for (index, group) in CotalRosterCards.groups(config: config, roster: roster).enumerated() {
            cards[index].renderRoster(group) { agent in
                let button = NSButton(title: "\(agent.name) · \(agent.status)", target: self, action: #selector(selectCard(_:)))
                button.tag = index
                button.isEnabled = roster.availability == .current
                button.cell?.lineBreakMode = .byTruncatingTail
                button.toolTip = agent.activity
                return button
            }
        }
    }
}

@MainActor
private final class NativeTileCard: NSStackView {
    let tile: WorkspaceConfig.Tile
    let video: NativeGuestView?
    let status = NSTextField(labelWithString: "")
    let primary = NSButton()
    let focusButton = NSButton(title: "Focus", target: nil, action: nil)
    let sendClipboard = NSButton(title: "Send current Mac text", target: nil, action: nil)
    private let clipboardStatus = NSTextField(labelWithString: "Connecting clipboard…")
    private(set) var clipboardConnected = false
    var hasLiveDesktop = false {
        didSet {
            focusButton.isEnabled = hasLiveDesktop
            sendClipboard.isEnabled = hasLiveDesktop && clipboardConnected
        }
    }
    private let roster = NSStackView()
    private let rosterScroll = NSScrollView()
    private var rosterHeight: NSLayoutConstraint?
    private let heading: NSTextField

    var selected = false {
        didSet { heading.textColor = selected ? .controlAccentColor : .labelColor }
    }

    init(tile: WorkspaceConfig.Tile) {
        self.tile = tile
        video = tile.kind == .macAnchor ? nil : NativeGuestView()
        heading = NSTextField(labelWithString: tile.label)
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 5
        edgeInsets = NSEdgeInsets(top: 5, left: 5, bottom: 5, right: 5)
        heading.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        focusButton.isEnabled = false
        focusButton.setAccessibilityLabel("Focus \(tile.label)")
        let header = NSStackView(views: tile.kind == .macAnchor
            ? [heading, NSView(), primary] : [heading, NSView(), focusButton, primary])
        header.orientation = .horizontal
        addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: widthAnchor, constant: -10).isActive = true
        header.setContentHuggingPriority(.required, for: .vertical)
        if let video {
            addArrangedSubview(video)
            video.heightAnchor.constraint(greaterThanOrEqualToConstant: 110).isActive = true
            video.widthAnchor.constraint(equalTo: widthAnchor, constant: -10).isActive = true
        }
        addArrangedSubview(status)
        if tile.sshTarget != nil {
            sendClipboard.isEnabled = false
            clipboardStatus.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            addArrangedSubview(clipboardStatus)
            addArrangedSubview(sendClipboard)
        } else if tile.kind == .macAnchor {
            clipboardStatus.isHidden = true
            addArrangedSubview(clipboardStatus)
        }
        setUpRoster()
        switch tile.kind {
        case .macAnchor:
            primary.title = "Return to Mac"
            status.stringValue = "Local workspace"
        case .rdp:
            primary.title = "Connect"
            status.stringValue = "Disconnected."
        case .moonlight:
            primary.title = "Connect"
            status.stringValue = "Disconnected."
        }
    }

    required init?(coder: NSCoder) { return nil }

    func updateClipboard(state: String) {
        switch state {
        case "connected", "focused":
            clipboardConnected = true
            clipboardStatus.stringValue = state == "focused" ? "Clipboard sharing with this desktop" : "Clipboard connected"
        case "unavailable":
            clipboardConnected = false
            clipboardStatus.stringValue = "Clipboard unavailable"
            clipboardStatus.toolTip = "Check SSH trust and the clipboard owner in the intended graphical login."
        case "helper_unavailable":
            clipboardConnected = false
            clipboardStatus.stringValue = "Mac clipboard helper unavailable"
        case "clipboard_unavailable":
            clipboardStatus.stringValue = "Mac pasteboard unavailable"
            clipboardStatus.isHidden = false
        case "no_text":
            clipboardStatus.stringValue = "Mac clipboard has no text within the size limit"
        case "send_failed", "invalid_clipboard_data":
            clipboardStatus.stringValue = "Clipboard transfer failed"
        case "sent":
            clipboardStatus.stringValue = "Text sent to clipboard helper"
        default:
            return
        }
        sendClipboard.isEnabled = hasLiveDesktop && clipboardConnected
    }

    private func setUpRoster() {
        roster.orientation = .vertical
        roster.alignment = .leading
        roster.spacing = 3
        rosterScroll.hasVerticalScroller = true
        rosterScroll.autohidesScrollers = true
        rosterScroll.drawsBackground = false
        let document = NativeRosterDocument()
        rosterScroll.documentView = document
        document.translatesAutoresizingMaskIntoConstraints = false
        roster.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(roster)
        addArrangedSubview(rosterScroll)
        let height = rosterScroll.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            height,
            rosterScroll.widthAnchor.constraint(equalTo: widthAnchor, constant: -10),
            document.widthAnchor.constraint(equalTo: rosterScroll.contentView.widthAnchor),
            roster.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            roster.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            roster.topAnchor.constraint(equalTo: document.topAnchor),
            roster.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ])
        rosterHeight = height
    }

    func renderRoster(_ group: [CotalRosterCard], buttonFor: (CotalRosterCard) -> NSButton) {
        for child in roster.arrangedSubviews {
            roster.removeArrangedSubview(child)
            child.removeFromSuperview()
        }
        for agent in group where !agent.unmapped { addAgent(agent, button: buttonFor(agent)) }
        let unmapped = group.filter(\.unmapped)
        if !unmapped.isEmpty {
            roster.addArrangedSubview(NSTextField(labelWithString: "Unmapped agents"))
            for agent in unmapped { addAgent(agent, button: buttonFor(agent)) }
        }
        let rows = group.reduce(unmapped.isEmpty ? 0 : 16) { $0 + ($1.activity == nil ? 24 : 46) }
        rosterHeight?.constant = CGFloat(min(rows, 96))
    }

    private func addAgent(_ agent: CotalRosterCard, button: NSButton) {
        addRosterRow(button)
        if let activity = agent.activity {
            let label = NSTextField(wrappingLabelWithString: activity)
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.maximumNumberOfLines = 2
            addRosterRow(label)
        }
    }

    private func addRosterRow(_ view: NSView) {
        roster.addArrangedSubview(view)
        view.widthAnchor.constraint(lessThanOrEqualTo: roster.widthAnchor).isActive = true
    }
}

private final class NativeRosterDocument: NSView {
    override var isFlipped: Bool { true }
}
#endif
