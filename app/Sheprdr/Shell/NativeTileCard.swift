#if canImport(CSheprdrRDP)
import AppKit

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
    let removeButton = icon("xmark", "Remove")
    private let moreButton = icon("ellipsis", "More")
    var makeMenu: (() -> NSMenu)?
    private let dot = NSView()
    private let heading = NSTextField(labelWithString: "")
    private let transport = NSTextField(labelWithString: "")
    private let notice = NSTextField(wrappingLabelWithString: "")
    private let pending = NSTextField(labelWithString: "↻")
    private var pendingReconnect = false
    private var awaitingTrust = false
    private let pasteError = NSTextField(labelWithString: "")
    private(set) var clipboardConnected = false
    private(set) var needsRDPSignIn = false

    var hasLiveDesktop = false {
        didSet {
            guard oldValue != hasLiveDesktop else { return }
            focusButton.isEnabled = hasLiveDesktop
            sendClipboard.isEnabled = hasLiveDesktop && clipboardConnected
        }
    }

    var selected = false {
        didSet { if oldValue != selected { styleBorder() } }
    }

    var isThumbnail = false {
        didSet { if oldValue != isThumbnail { needsLayout = true } }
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
        transport.font = .systemFont(ofSize: 9, weight: .bold)
        transport.textColor = .secondaryLabelColor
        transport.alignment = .center
        transport.wantsLayer = true
        transport.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.09).cgColor
        transport.layer?.cornerRadius = 5
        moreButton.target = self
        moreButton.action = #selector(showMenu)
        focusButton.isEnabled = false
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
        if let video { addSubview(video) }
        for item in [dot, heading, transport, zoomButton, sendClipboard, popOutButton, moreButton, status,
                     pasteError, pending, doctorButton, focusButton, primary, removeButton, notice, trustButton] {
            addSubview(item)
        }
        updateProfile(tile, pendingReconnect: false)
    }

    required init?(coder: NSCoder) { return nil }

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
        dot.frame = NSRect(x: 10, y: header / 2 - 4, width: 8, height: 8)
        var right = width - 6
        if isThumbnail && !doctorButton.isHidden {
            right -= 24
            doctorButton.frame = NSRect(x: right, y: 2, width: 24, height: 24)
        }
        for button in [moreButton, popOutButton, sendClipboard, zoomButton] {
            button.isHidden = isThumbnail
            if button.isHidden { continue }
            right -= 24
            button.frame = NSRect(x: right, y: header / 2 - 12, width: 24, height: 24)
        }
        right -= transport.intrinsicContentSize.width + 12
        transport.frame = NSRect(x: right, y: header / 2 - 8, width: transport.intrinsicContentSize.width + 8, height: 16)
        heading.frame = NSRect(x: 23, y: header / 2 - 9, width: max(0, right - 28), height: 18)

        let bottom = bounds.height - footer
        pending.isHidden = isThumbnail || !pendingReconnect
        pasteError.isHidden = isThumbnail || pasteError.stringValue.isEmpty
        trustButton.isHidden = isThumbnail || !awaitingTrust
        for item in [primary, focusButton, removeButton] { item.isHidden = isThumbnail }
        if !isThumbnail {
            right = width - 6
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
        if !notice.isHidden {
            let buttonHeight: CGFloat = trustButton.isHidden ? 0 : 34
            let textWidth = max(0, body.width - 24)
            notice.preferredMaxLayoutWidth = textWidth
            let height = min(max(0, body.height - buttonHeight), notice.intrinsicContentSize.height)
            notice.frame = NSRect(x: 12, y: body.midY - (height + buttonHeight) / 2, width: textWidth, height: height)
            trustButton.frame = NSRect(x: body.midX - 78, y: notice.frame.maxY + 3, width: 156, height: 30)
        }
    }

    func updateProfile(_ profile: WorkspaceConfig.Tile, pendingReconnect: Bool) {
        if needsRDPSignIn && !tile.hasSameRDPLogin(as: profile) { showEnded(.disconnected) }
        if tile.sshTarget != profile.sshTarget || sendClipboard.toolTip == nil {
            clipboardConnected = false
            sendClipboard.isEnabled = false
            sendClipboard.toolTip = profile.sshTarget == nil ? "Paste Mac text with ⌘V" : "Connecting clipboard…"
        }
        tile = profile
        heading.stringValue = profile.label
        heading.toolTip = profile.label
        transport.stringValue = profile.kind == .rdp ? "RDP" : "SUNSHINE"
        self.pendingReconnect = pendingReconnect
        focusButton.setAccessibilityLabel("Focus " + profile.label)
        setAccessibilityLabel(profile.label)
        needsLayout = true
    }

    func showTrustRequest(for profile: WorkspaceConfig.Tile) {
        guard !awaitingTrust else { return }
        awaitingTrust = true
        notice.stringValue = "Trust the desktop at \(profile.host ?? ""):\(profile.port ?? 3389)? Sheprdr will remember it for future connections."
        notice.toolTip = notice.stringValue
        notice.isHidden = false
        trustButton.isHidden = isThumbnail
        status.stringValue = "First connection"
        primary.title = "Cancel"
        needsLayout = true
    }

    func hideTrustRequest() {
        awaitingTrust = false
        trustButton.isHidden = true
        notice.isHidden = true
    }

    func showPasteError(_ message: String?) {
        pasteError.stringValue = message ?? ""
        pasteError.toolTip = message
        needsLayout = true
    }

    func showConnecting() {
        guard primary.title != "Cancel" || status.stringValue != "Connecting…" else { return }
        needsRDPSignIn = false
        doctorButton.isHidden = true
        hideTrustRequest()
        showPasteError(nil)
        dot.layer?.backgroundColor = NSColor.systemOrange.cgColor
        status.stringValue = "Connecting…"
        status.toolTip = nil
        primary.title = "Cancel"
    }

    func showReady(_ session: any NativeDesktopSession) {
        if let video {
            let visible = video.isVisibleForPresentation
            (session as? MoonlightDesktopSession)?.setVideoPaused(!visible)
            if visible {
                session.present(in: video)
                hasLiveDesktop = video.hasFrame
            }
        }
        let message = hasLiveDesktop ? "Connected" : "Waiting for desktop image…"
        if status.stringValue != message {
            status.stringValue = message
            dot.layer?.backgroundColor = (hasLiveDesktop ? NSColor.systemGreen : .systemOrange).cgColor
        }
        if primary.title != "Disconnect" { primary.title = "Disconnect" }
    }

    func showEnded(_ result: NativeDesktopStatus) {
        hideTrustRequest()
        showPasteError(nil)
        hasLiveDesktop = false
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
        doctorButton.isHidden = result == .disconnected
        dot.layer?.backgroundColor = (doctorButton.isHidden ? NSColor.systemGray : .systemRed).cgColor
        if !doctorButton.isHidden {
            notice.stringValue = status.stringValue
            notice.toolTip = notice.stringValue
            notice.isHidden = false
        }
    }

    func updateClipboard(state: String) {
        switch state {
        case "connected", "focused":
            clipboardConnected = true
            sendClipboard.toolTip = state == "focused" ? "Clipboard sharing • Send current Mac text" : "Clipboard connected • Send current Mac text"
        case "unavailable":
            clipboardConnected = false
            sendClipboard.toolTip = "Clipboard unavailable. Check SSH trust and the graphical login."
        case "helper_unavailable":
            clipboardConnected = false
            sendClipboard.toolTip = "Mac clipboard helper unavailable"
        case "clipboard_unavailable": sendClipboard.toolTip = "Mac pasteboard unavailable"
        case "no_text": sendClipboard.toolTip = "Mac clipboard has no text within the size limit"
        case "send_failed", "invalid_clipboard_data": sendClipboard.toolTip = "Clipboard transfer failed"
        case "sent": sendClipboard.toolTip = "Text sent to clipboard helper"
        default: return
        }
        sendClipboard.isEnabled = hasLiveDesktop && clipboardConnected
        sendClipboard.contentTintColor = clipboardConnected ? .controlAccentColor : .secondaryLabelColor
    }
}
#endif
