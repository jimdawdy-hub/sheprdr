#if canImport(CSheprdrRDP)
import AppKit

extension MicrophoneSharing.State {
    var title: String {
        switch self {
        case .off: return "Off"
        case .waiting: return "Waiting for permission"
        case .ready: return "Ready"
        case .capturing: return "Capturing"
        }
    }
}

@MainActor
final class NativeTileCard: NSView {
    private(set) var tile: WorkspaceConfig.Tile
    let video: NativeGuestView? = NativeGuestView()
    let status = NSTextField(labelWithString: "Disconnected")
    let primary = NSButton(title: "Connect", target: nil, action: nil)
    let trustButton = NSButton(title: "Trust & Connect", target: nil, action: nil)
    let focusButton = icon("scope", "Focus")
    let zoomButton = icon("arrow.up.left.and.arrow.down.right", "Zoom")
    let popOutButton = icon("macwindow.on.rectangle", "Pop Out")
    let doctorButton = icon("stethoscope", "Connection Doctor")
    let sendClipboard = icon("doc.on.clipboard", "Send current Mac text")
    let speakerButton = icon("speaker.slash.fill", "Unmute desktop audio")
    let microphoneButton = icon("mic.slash", "Microphone Off · Share Microphone")
    let cameraButton = icon("video.slash", "Camera Off · Share Camera")
    let removeButton = icon("xmark", "Remove")
    private let moreButton = icon("ellipsis", "More")
    var makeMenu: (() -> NSMenu)?
    var onRename: ((String) -> Void)?
    var onReorder: ((String) -> Void)?
    var onFiles: (([URL]) -> Void)? {
        didSet { if onFiles == nil { dropHint.isHidden = true } }
    }
    var onEditProfile: (() -> Void)?
    var onSelectThumbnail: (() -> Void)?
    private static let tileIDType = NSPasteboard.PasteboardType("org.sheprdr.tile-id")
    private static let rdpClipboardHint = "RDP clipboard · Two-way text and images"
    private var dragStart: NSPoint?
    private let dot = NSView()
    private let heading = NSTextField(labelWithString: "")
    private let transport = pill()
    private let telemetry = pill()
    private let dropHint = pill()
    private let transfer = NSButton(title: "", target: nil, action: nil)
    private var agentPill: NSTextField?
    private let notice = NSTextField(wrappingLabelWithString: "")
    private let pending = NSTextField(labelWithString: "↻")
    private var pendingReconnect = false
    private(set) var trustFingerprint: String?
    private var hasFailure = false
    let pasteError = NSTextField(labelWithString: "")
    private var toast: Task<Void, Never>?
    private(set) var clipboardConnected = false
    private var clipboardDetail: String?
    var clipboardDisabled = false {
        didSet {
            guard oldValue != clipboardDisabled else { return }
            updateClipboardControl()
            needsLayout = true
        }
    }
    var oneWayClipboard = false {
        didSet { if oldValue != oneWayClipboard { updateClipboardControl() } }
    }
    private(set) var needsRDPSignIn = false
    var activity = "" {
        didSet { if hasLiveDesktop && activity != oldValue { updateReadyStatus() } }
    }

    var audible = false {
        didSet {
            guard oldValue != audible else { return }
            let title = audible ? "Mute desktop audio" : "Unmute desktop audio"
            let symbol = audible ? "speaker.wave.2.fill" : "speaker.slash.fill"
            speakerButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
            speakerButton.state = audible ? .on : .off
            speakerButton.contentTintColor = audible ? .controlAccentColor : .secondaryLabelColor
            speakerButton.title = title
            speakerButton.imagePosition = .imageOnly
            speakerButton.toolTip = title
            speakerButton.setAccessibilityLabel(title)
        }
    }

    func showMicrophone(_ state: MicrophoneSharing.State) {
        let symbol: String
        switch state {
        case .off: symbol = "mic.slash"
        case .waiting: symbol = "hourglass"
        case .ready: symbol = "mic"
        case .capturing: symbol = "waveform"
        }
        let action = state == .off ? "Share Microphone" : "Stop Sharing Microphone"
        let title = "Microphone \(state.title) · \(tile.label) · \(action)"
        showInput(microphoneButton, title: title, symbol: symbol, active: state != .off)
    }

    func showCamera(_ state: CameraSharing.State) {
        let symbol: String
        switch state {
        case .off: symbol = "video.slash"
        case .waiting: symbol = "hourglass"
        case .waitingForDesktop: symbol = "clock"
        case .ready: symbol = "video"
        case .capturing, .sending: symbol = "video.fill"
        }
        let action = state == .off ? "Share Camera" : "Stop Sharing Camera"
        let title = "Camera \(state.rawValue) · \(tile.label) · \(action)"
        showInput(cameraButton, title: title, symbol: symbol, active: state != .off)
    }

    private func showInput(_ button: NSButton, title: String, symbol: String, active: Bool) {
        button.title = title
        button.imagePosition = .imageOnly
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.contentTintColor = active ? .systemOrange : .secondaryLabelColor
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
    }

    private var ready = false {
        didSet {
            guard ready != oldValue else { return }
            speakerButton.isEnabled = ready
            microphoneButton.isEnabled = ready && tile.kind == .rdp
            cameraButton.isEnabled = ready && tile.kind == .rdp
            if !ready { dropHint.isHidden = true }
        }
    }

    var hasLiveDesktop = false {
        didSet {
            guard oldValue != hasLiveDesktop else { return }
            ready = hasLiveDesktop
            focusButton.isEnabled = hasLiveDesktop
            updateClipboardControl()
        }
    }

    var selected = false {
        didSet { if oldValue != selected { styleBorder() } }
    }

    var broadcasting = false {
        didSet { if oldValue != broadcasting { styleBorder() } }
    }

    var isThumbnail = false {
        didSet {
            guard oldValue != isThumbnail else { return }
            dragStart = nil
            doctorButton.isHidden = isThumbnail || !hasFailure
            needsLayout = true
        }
    }

    var isDetached = false {
        didSet {
            guard oldValue != isDetached else { return }
            let title = isDetached ? "Return to Workspace" : "Pop Out"
            let symbol = isDetached ? "rectangle.inset.filled" : "macwindow.on.rectangle"
            popOutButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            popOutButton.toolTip = title
            popOutButton.setAccessibilityLabel(title)
        }
    }

    override var isFlipped: Bool { true }

    private static func icon(_ symbol: String, _ title: String) -> NSButton {
        let button = NSButton(title: title, target: nil, action: nil)
        button.isBordered = false
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        button.imagePosition = .imageOnly
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = title
        button.setAccessibilityLabel(title)
        return button
    }

    private static func pill() -> NSTextField {
        let field = NSTextField(labelWithString: "")
        field.lineBreakMode = .byTruncatingTail
        field.font = .systemFont(ofSize: 9, weight: .bold)
        field.textColor = .secondaryLabelColor
        field.alignment = .center
        field.wantsLayer = true
        field.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.09).cgColor
        field.layer?.cornerRadius = 5
        return field
    }

    func showTelemetry(_ text: String?, detail: String?) {
        let value = text ?? ""
        let hint = detail ?? text
        guard telemetry.stringValue != value || telemetry.toolTip != hint else { return }
        telemetry.stringValue = value
        telemetry.toolTip = hint
        needsLayout = true
    }

    func showTransfer(_ text: String?, link: Bool = false) {
        let title = text ?? ""
        let actionable = link && !title.isEmpty
        guard transfer.title != title || transfer.isEnabled != actionable else { return }
        transfer.title = title
        transfer.toolTip = text
        transfer.setAccessibilityLabel(title)
        transfer.setAccessibilityRole(actionable ? .link : .staticText)
        transfer.isEnabled = actionable
        transfer.contentTintColor = actionable ? .systemCyan : .white
        transfer.image = NSImage(systemSymbolName: actionable ? "pencil" : "arrow.up.doc", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        needsLayout = true
    }

    @objc private func editTransferProfile() {
        guard transfer.isEnabled, !transfer.isHidden else { return }
        onEditProfile?()
    }

    func showAgents(_ agents: [CotalRosterCard], stale: Bool) {
        guard let first = agents.first else {
            guard let agentPill else { return }
            agentPill.removeFromSuperview()
            self.agentPill = nil
            needsLayout = true
            return
        }
        let field = agentPill ?? Self.pill()
        if agentPill == nil {
            addSubview(field)
            agentPill = field
        }
        let state = stale ? "Stale" : first.status
        let count = agents.count > 1 ? " +\(agents.count - 1)" : ""
        field.stringValue = "\(state) · \(first.name)\(count)"
        field.toolTip = agents.map { agent in
            [agent.name, agent.status, agent.activity].compactMap { $0 }.joined(separator: " · ")
        }.joined(separator: "\n")
        let color = stale ? NSColor.systemOrange : .systemCyan
        field.textColor = color
        field.layer?.backgroundColor = color.withAlphaComponent(0.14).cgColor
        needsLayout = true
    }

    init(tile: WorkspaceConfig.Tile) {
        self.tile = tile
        super.init(frame: .zero)
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedRed: 0.135, green: 0.146, blue: 0.17, alpha: 1).cgColor
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        styleBorder()
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.layer?.backgroundColor = NSColor.systemGray.cgColor
        heading.font = .systemFont(ofSize: 12, weight: .semibold)
        heading.lineBreakMode = .byTruncatingTail
        heading.usesSingleLineMode = true
        heading.delegate = self
        telemetry.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        telemetry.textColor = .systemTeal
        telemetry.layer?.backgroundColor = NSColor.systemTeal.withAlphaComponent(0.13).cgColor
        telemetry.isHidden = true
        dropHint.stringValue = "Drop files to send"
        dropHint.font = .systemFont(ofSize: 12, weight: .semibold)
        dropHint.textColor = .white
        dropHint.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.78).cgColor
        dropHint.layer?.borderColor = NSColor.systemTeal.withAlphaComponent(0.8).cgColor
        dropHint.layer?.borderWidth = 1
        dropHint.layer?.cornerRadius = 9
        dropHint.isHidden = true
        transfer.isBordered = false
        transfer.isHidden = true
        transfer.isEnabled = false
        transfer.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        transfer.cell?.lineBreakMode = .byTruncatingMiddle
        transfer.imagePosition = .imageLeading
        transfer.wantsLayer = true
        transfer.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.82).cgColor
        transfer.layer?.cornerRadius = 11
        transfer.target = self
        transfer.action = #selector(editTransferProfile)
        moreButton.target = self
        moreButton.action = #selector(showMenu)
        focusButton.isEnabled = false
        speakerButton.setButtonType(.toggle)
        speakerButton.isEnabled = false
        microphoneButton.isEnabled = false
        microphoneButton.isHidden = tile.kind != .rdp
        cameraButton.isEnabled = false
        cameraButton.isHidden = tile.kind != .rdp
        sendClipboard.isEnabled = false
        sendClipboard.toolTip = nil
        removeButton.toolTip = "Remove from workspace. Keep this profile in Settings."
        primary.isBordered = false
        primary.font = .systemFont(ofSize: 12, weight: .medium)
        primary.contentTintColor = .controlAccentColor
        notice.alignment = .center
        notice.isHidden = true
        trustButton.isHidden = true
        doctorButton.isHidden = true
        doctorButton.contentTintColor = .systemOrange
        pending.toolTip = "Profile changes apply on reconnect."
        pending.textColor = .systemOrange
        for field in [status, pasteError] {
            field.font = .systemFont(ofSize: 11)
            field.lineBreakMode = .byTruncatingTail
        }
        status.textColor = .secondaryLabelColor
        pasteError.textColor = .systemOrange
        pasteError.isHidden = true
        if let video {
            video.registerForDraggedTypes([.fileURL])
            addSubview(video)
        }
        for item in [dot, heading, transport, telemetry, zoomButton, speakerButton, microphoneButton, cameraButton, sendClipboard, popOutButton,
                     moreButton, status, pasteError, pending, doctorButton, focusButton, primary, removeButton,
                     notice, trustButton, transfer, dropHint] {
            addSubview(item)
        }
        registerForDraggedTypes([Self.tileIDType, .fileURL])
        updateProfile(tile, pendingReconnect: false)
    }

    required init?(coder: NSCoder) { return nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        isThumbnail || super.acceptsFirstMouse(for: event)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if hit === transfer && transfer.isEnabled { return transfer }
        if isThumbnail || hit === dot || hit === transport || hit === telemetry || hit === agentPill ||
            (hit === heading && !heading.isEditable) {
            return self
        }
        if hit === dropHint || hit === transfer { return video }
        return hit
    }

    override func mouseDown(with event: NSEvent) {
        dragStart = nil
        if isThumbnail {
            onSelectThumbnail?()
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        if event.clickCount == 1, point.y < (video?.frame.minY ?? 0), onReorder != nil,
           !event.modifierFlags.contains(.control), !heading.isEditable {
            dragStart = point
            return
        }
        guard event.clickCount == 2, heading.frame.contains(point), onRename != nil else {
            super.mouseDown(with: event)
            return
        }
        heading.isEditable = true
        heading.selectText(nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - start.x, point.y - start.y) >= 4,
              let image = NSImage(systemSymbolName: "rectangle.on.rectangle", accessibilityDescription: tile.label) else { return }
        dragStart = nil
        let item = NSPasteboardItem()
        item.setString(tile.id, forType: Self.tileIDType)
        let drag = NSDraggingItem(pasteboardWriter: item)
        drag.setDraggingFrame(NSRect(x: point.x - 16, y: point.y - 12, width: 32, height: 24), contents: image)
        beginDraggingSession(with: [drag], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        guard dragStart != nil else { return }
        dragStart = nil
        if focusButton.isEnabled { focusButton.performClick(nil) }
    }

    private func sourceID(_ sender: any NSDraggingInfo) -> String? {
        guard onReorder != nil, let source = sender.draggingSource as? NativeTileCard,
              source.tile.id != tile.id, sender.draggingSourceOperationMask.contains(.move),
              sender.draggingPasteboard.string(forType: Self.tileIDType) == source.tile.id else { return nil }
        return source.tile.id
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let reorder = sourceID(sender) != nil
        let files = !reorder && acceptsFiles(sender)
        dropHint.isHidden = !files
        return files ? .copy : (reorder ? .move : [])
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        draggingEntered(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        dropHint.isHidden = true
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        dropHint.isHidden = true
    }

    private func acceptsFiles(_ sender: any NSDraggingInfo) -> Bool {
        ready && onFiles != nil && sender.draggingSourceOperationMask.contains(.copy) &&
            sender.draggingPasteboard.availableType(from: [.fileURL]) != nil
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        dropHint.isHidden = true
        if let id = sourceID(sender), let onReorder {
            onReorder(id)
            return true
        }
        guard acceptsFiles(sender), let onFiles,
              let urls = sender.draggingPasteboard.readObjects(
                forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
              ) as? [URL], !urls.isEmpty else { return false }
        onFiles(urls)
        return true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        makeMenu?() ?? super.menu(for: event)
    }

    @objc private func showMenu() {
        guard let menu = makeMenu?(), menu.numberOfItems > 0 else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: moreButton.frame.minX, y: moreButton.frame.maxY), in: self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        styleBorder()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        styleBorder()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        styleBorder()
    }

    private func styleBorder() {
        if broadcasting {
            layer?.borderWidth = 3
            layer?.borderColor = NSColor(srgbRed: 0.86, green: 0.08, blue: 0.24, alpha: 1).cgColor
            return
        }
        layer?.borderWidth = selected ? 2 : 1 / (window?.backingScaleFactor ?? 1)
        layer?.borderColor = (selected ? NSColor.controlAccentColor : .white.withAlphaComponent(0.19)).cgColor
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let header: CGFloat = isThumbnail ? 28 : 34
        let footer: CGFloat = isThumbnail ? 0 : 28
        let body = NSRect(x: 2, y: header, width: max(0, width - 4), height: max(0, bounds.height - header - footer - 2))
        video?.frame = body
        let hintWidth = min(max(0, body.width - 12), dropHint.intrinsicContentSize.width + 20)
        dropHint.frame = NSRect(x: body.midX - hintWidth / 2, y: body.midY - 10, width: hintWidth, height: 20)
        transfer.isHidden = transfer.title.isEmpty || !notice.isHidden || body.height < 32 || body.width < 58
        if !transfer.isHidden {
            let size = min(body.width - 16, ceil(transfer.intrinsicContentSize.width) + 20)
            transfer.frame = NSRect(x: body.midX - size / 2, y: body.maxY - 30, width: size, height: 22)
        }
        layoutHeader(height: header)
        layoutFooter(height: footer)
        layoutNotice(in: body)
    }

    private func layoutHeader(height header: CGFloat) {
        let width = bounds.width
        dot.frame = NSRect(x: 10, y: header / 2 - 4, width: 8, height: 8)
        var right = width - 6
        let actionWidth = min(24, max(18, floor((width - 78) / (tile.kind == .rdp ? 7 : 5))))
        for button in [moreButton, popOutButton, sendClipboard, cameraButton, microphoneButton, speakerButton, zoomButton] {
            button.isHidden = isThumbnail || (button === sendClipboard && clipboardDisabled) ||
                ((button === microphoneButton || button === cameraButton) && tile.kind != .rdp)
            if button.isHidden { continue }
            right -= actionWidth
            button.frame = NSRect(x: right, y: header / 2 - 12, width: actionWidth, height: 24)
        }

        // Leave space for the name and agent before fitting optional badges.
        let titleWidth = min(ceil(heading.intrinsicContentSize.width), 84)
        let reserved = 28 + titleWidth + (agentPill == nil ? 0 : 36)
        for field in [telemetry, transport] {
            let size = ceil(field.intrinsicContentSize.width) + 8
            field.isHidden = field.stringValue.isEmpty || right - size - 4 < reserved
            if field.isHidden { continue }
            right -= size + 4
            field.frame = NSRect(x: right, y: header / 2 - 8, width: size, height: 16)
        }
        if let agentPill {
            let size = min(agentPill.intrinsicContentSize.width + 8, right - 32 - titleWidth)
            agentPill.isHidden = size < 32
            if !agentPill.isHidden {
                right -= size + 4
                agentPill.frame = NSRect(x: right, y: header / 2 - 8, width: size, height: 16)
            }
        }
        heading.frame = NSRect(x: 23, y: header / 2 - 9, width: max(0, right - 28), height: 18)
        let detail = telemetry.isHidden ? telemetry.toolTip : nil
        heading.toolTip = [tile.label, detail].compactMap { $0 }.joined(separator: "\n")
    }

    private func layoutFooter(height footer: CGFloat) {
        let bottom = bounds.height - footer
        pending.isHidden = isThumbnail || !pendingReconnect
        pasteError.isHidden = isThumbnail || pasteError.stringValue.isEmpty
        for item in [primary, focusButton, removeButton] { item.isHidden = isThumbnail }
        if !isThumbnail {
            var right = bounds.width - 6
            for item in [removeButton, primary, focusButton, doctorButton] where !item.isHidden {
                let size: CGFloat = item === primary ? 76 : 22
                right -= size
                item.frame = NSRect(x: right, y: bottom + 2, width: size, height: 23)
            }
            pending.frame = NSRect(x: right - 18, y: bottom + 5, width: 18, height: 18)
            status.frame = NSRect(x: 10, y: bottom + 6, width: max(0, right - 14 - (pending.isHidden ? 0 : 18)), height: 17)
            pasteError.frame = status.frame
        }
        status.isHidden = isThumbnail || !pasteError.isHidden
    }

    private func layoutNotice(in body: NSRect) {
        trustButton.isHidden = isThumbnail || trustFingerprint == nil
        guard !notice.isHidden else { return }
        let buttonHeight: CGFloat = trustButton.isHidden ? 0 : 34
        let textWidth = max(0, body.width - 24)
        notice.preferredMaxLayoutWidth = textWidth
        let height = min(max(0, body.height - buttonHeight), notice.intrinsicContentSize.height)
        notice.frame = NSRect(x: 12, y: body.midY - (height + buttonHeight) / 2, width: textWidth, height: height)
        trustButton.frame = NSRect(x: body.midX - 78, y: notice.frame.maxY + 3, width: 156, height: 30)
    }

    func updateProfile(_ profile: WorkspaceConfig.Tile, pendingReconnect: Bool) {
        if needsRDPSignIn && !tile.hasSameRDPLogin(as: profile) { showEnded(.disconnected) }
        let rdp = profile.kind == .rdp
        if tile.kind != profile.kind || (!rdp && tile.sshTarget != profile.sshTarget) || sendClipboard.toolTip == nil {
            clipboardConnected = false
            clipboardDetail = nil
            sendClipboard.setAccessibilityLabel(rdp ? "Send current Mac text or image" : "Send current Mac text")
        }
        tile = profile
        updateClipboardControl()
        if !heading.isEditable { heading.stringValue = profile.label }
        heading.toolTip = profile.label
        transport.stringValue = profile.kind == .rdp ? "RDP" : "SUNSHINE"
        self.pendingReconnect = pendingReconnect
        focusButton.setAccessibilityLabel("Focus " + profile.label)
        setAccessibilityLabel(profile.label)
        needsLayout = true
    }

    func showTrustRequest(for profile: WorkspaceConfig.Tile, fingerprint: String) {
        ready = false
        guard trustFingerprint != fingerprint else { return }
        trustFingerprint = fingerprint
        let address = "\(DesktopDiscovery.urlHost(profile.host ?? "")):\(profile.port ?? 3389)"
        let groups = fingerprint.replacingOccurrences(of: "(.{8})(?=.)", with: "$1 ", options: .regularExpression)
        notice.stringValue = "Verify SHA-256 for \(address)\n\(groups)"
        notice.toolTip = "\(address) • SHA-256\n\(fingerprint)"
        notice.isHidden = false
        trustButton.isHidden = isThumbnail
        status.stringValue = "First connection"
        primary.title = "Cancel"
        needsLayout = true
    }

    func hideTrustRequest() {
        trustFingerprint = nil
        trustButton.isHidden = true
        notice.isHidden = true
    }

    func showPasteError(_ message: String?) {
        pasteError.stringValue = message ?? ""
        pasteError.toolTip = message
        needsLayout = true
    }

    func showToast(_ message: String) {
        guard hasLiveDesktop else { return }
        showPasteError(nil)
        toast?.cancel()
        status.stringValue = message
        status.toolTip = message
        toast = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            self.toast = nil
            self.updateReadyStatus()
        }
    }

    private func resetActivity() {
        toast?.cancel()
        toast = nil
        activity = ""
    }

    func showConnecting() {
        ready = false
        guard primary.title != "Cancel" || status.stringValue != "Connecting…" else { return }
        resetActivity()
        needsRDPSignIn = false
        hasFailure = false
        doctorButton.isHidden = true
        hideTrustRequest()
        showPasteError(nil)
        dot.layer?.backgroundColor = NSColor.systemOrange.cgColor
        status.stringValue = "Connecting…"
        status.toolTip = nil
        primary.title = "Cancel"
    }

    func showReady(_ session: any NativeDesktopSession, present: Bool = true) {
        if let video {
            let visible = video.isVisibleForPresentation
            (session as? MoonlightDesktopSession)?.setVideoPaused(!visible)
            if visible {
                if present { session.present(in: video) }
                hasLiveDesktop = video.hasFrame
            }
        }
        ready = true
        updateReadyStatus()
        if primary.title != "Disconnect" { primary.title = "Disconnect" }
    }

    private func updateReadyStatus() {
        guard toast == nil else { return }
        let connected = activity.isEmpty ? "Connected" : "Connected · \(activity)"
        let message = hasLiveDesktop ? connected : "Waiting for desktop image…"
        if status.stringValue != message {
            status.stringValue = message
            status.toolTip = message
            dot.layer?.backgroundColor = (hasLiveDesktop ? NSColor.systemGreen : .systemOrange).cgColor
        }
    }

    func showEnded(_ result: NativeDesktopStatus) {
        ready = false
        hideTrustRequest()
        showPasteError(nil)
        hasLiveDesktop = false
        resetActivity()
        needsRDPSignIn = result == .signInRequired
        primary.title = needsRDPSignIn ? "Sign In…" : "Reconnect"
        if needsRDPSignIn {
            status.stringValue = "RDP sign-in failed."
        } else if case let .failed(message) = result {
            status.stringValue = message
        } else {
            status.stringValue = "Disconnected."
        }
        status.toolTip = status.stringValue
        hasFailure = result != .disconnected
        doctorButton.isHidden = isThumbnail || !hasFailure
        dot.layer?.backgroundColor = (hasFailure ? NSColor.systemRed : .systemGray).cgColor
        if hasFailure {
            notice.stringValue = status.stringValue
            notice.toolTip = notice.stringValue
            notice.isHidden = false
        }
    }

    func updateClipboard(state: String) {
        let rdp = tile.kind == .rdp
        let detail: String
        switch state {
        case "connected", "focused":
            clipboardConnected = true
            let status = state == "focused" ? "Clipboard sharing" : "Clipboard connected"
            detail = rdp ? "\(status) • Send current Mac clipboard" : "\(status) • Send current Mac text"
        case "unavailable", "helper_unavailable":
            clipboardConnected = false
            if rdp {
                detail = "Unavailable. Check clipboard redirection on the remote desktop."
            } else {
                detail = state == "helper_unavailable" ? "Mac clipboard helper unavailable" :
                    "Clipboard unavailable. Check SSH trust and the graphical login."
            }
        case "clipboard_unavailable": detail = "Mac pasteboard unavailable"
        case "no_text": detail = rdp ? "No supported content within the size limit" : "Mac clipboard has no text within the size limit"
        case "send_failed", "invalid_clipboard_data": detail = "Clipboard transfer failed"
        case "sent":
            detail = "Copied to \(tile.label)"
            if rdp { showToast(detail) }
        default: return
        }
        clipboardDetail = detail
        updateClipboardControl()
    }

    private func updateClipboardControl() {
        sendClipboard.isHidden = isThumbnail || clipboardDisabled
        sendClipboard.isEnabled = !clipboardDisabled && hasLiveDesktop && clipboardConnected
        sendClipboard.contentTintColor = clipboardConnected ? .controlAccentColor : .secondaryLabelColor
        if tile.kind == .rdp {
            let hint = oneWayClipboard ? "RDP clipboard · Mac → guest only · Text and images" : Self.rdpClipboardHint
            sendClipboard.toolTip = [hint, clipboardDetail].compactMap { $0 }.joined(separator: "\n")
        } else {
            let detail = clipboardDetail ?? (tile.sshTarget == nil ? "Paste Mac text with ⌘V" : "Connecting clipboard…")
            sendClipboard.toolTip = oneWayClipboard ? "Mac → guest only\n" + detail : detail
        }
    }
}

extension NativeTileCard: NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }
}

extension NativeTileCard: NSTextFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        textView.string = tile.label
        window?.makeFirstResponder(nil)
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard heading.isEditable else { return }
        let label = heading.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        heading.isEditable = false
        heading.isSelectable = false
        heading.stringValue = tile.label
        guard !label.isEmpty, label != tile.label, label.rangeOfCharacter(from: .controlCharacters) == nil else { return }
        onRename?(label)
    }
}
#endif
