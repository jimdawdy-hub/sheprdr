#if canImport(CSheprdrRDP)
import AppKit

@MainActor
final class NativeTileCard: NSStackView {
    private(set) var tile: WorkspaceConfig.Tile
    let video: NativeGuestView?
    let status = NSTextField(labelWithString: "")
    let primary = NSButton()
    let trustButton = NSButton(title: "Trust & Connect", target: nil, action: nil)
    private let trustText = NSTextField(wrappingLabelWithString: "")
    private let trustPanel = NSStackView()
    let focusButton = NSButton(title: "Focus", target: nil, action: nil)
    let sendClipboard = NSButton(title: "Send current Mac text", target: nil, action: nil)
    private let clipboardStatus = NSTextField(labelWithString: "Connecting clipboard…")
    private let pasteError = NSTextField(wrappingLabelWithString: "")
    private(set) var clipboardConnected = false
    private(set) var needsRDPSignIn = false
    var hasLiveDesktop = false {
        didSet {
            focusButton.isEnabled = hasLiveDesktop
            sendClipboard.isEnabled = hasLiveDesktop && clipboardConnected
        }
    }
    let removeButton = NSButton(title: "Remove", target: nil, action: nil)
    private let pending = NSTextField(labelWithString: "Applies on reconnect")
    private let heading: NSTextField

    func updateProfile(_ profile: WorkspaceConfig.Tile, pendingReconnect: Bool) {
        if needsRDPSignIn && !tile.hasSameRDPLogin(as: profile) { showEnded(.disconnected) }
        tile = profile
        heading.stringValue = profile.label
        pending.isHidden = !pendingReconnect
        focusButton.setAccessibilityLabel("Focus " + profile.label)
    }

    func showClipboardControls(_ visible: Bool) {
        clipboardStatus.isHidden = !visible
        sendClipboard.isHidden = !visible
    }

    var selected = false {
        didSet { heading.textColor = selected ? .controlAccentColor : .labelColor }
    }

    init(tile: WorkspaceConfig.Tile) {
        self.tile = tile
        video = NativeGuestView()
        heading = NSTextField(labelWithString: tile.label)
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 5
        edgeInsets = NSEdgeInsets(top: 5, left: 5, bottom: 5, right: 5)
        heading.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        focusButton.isEnabled = false
        focusButton.setAccessibilityLabel("Focus \(tile.label)")
        heading.lineBreakMode = .byTruncatingTail
        heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        removeButton.toolTip = "Disconnect and remove this tile for this run. Its profile stays in Settings."
        let header = NSStackView(views: [heading, NSView(), removeButton])
        addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: widthAnchor, constant: -10).isActive = true
        if let video {
            addArrangedSubview(video)
            video.widthAnchor.constraint(equalTo: widthAnchor, constant: -10).isActive = true
            trustText.alignment = .center
            trustPanel.orientation = .vertical
            trustPanel.addArrangedSubview(trustText)
            trustPanel.addArrangedSubview(trustButton)
            trustPanel.translatesAutoresizingMaskIntoConstraints = false
            video.addSubview(trustPanel)
            NSLayoutConstraint.activate([
                trustPanel.centerXAnchor.constraint(equalTo: video.centerXAnchor),
                trustPanel.centerYAnchor.constraint(equalTo: video.centerYAnchor),
                trustPanel.widthAnchor.constraint(equalTo: video.widthAnchor, constant: -16),
                trustText.widthAnchor.constraint(equalTo: trustPanel.widthAnchor)
            ])
            trustPanel.isHidden = true
        }
        primary.title = "Connect"
        status.stringValue = "Disconnected"
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let controls = NSStackView(views: [status, NSView(), focusButton, primary])
        addArrangedSubview(controls)
        controls.widthAnchor.constraint(equalTo: widthAnchor, constant: -10).isActive = true
        pending.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        addArrangedSubview(pending)
        clipboardStatus.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        clipboardStatus.lineBreakMode = .byTruncatingTail
        addArrangedSubview(clipboardStatus)
        addArrangedSubview(sendClipboard)
        pasteError.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        pasteError.isHidden = true
        addArrangedSubview(pasteError)
        updateProfile(tile, pendingReconnect: false)
        setAccessibilityLabel(tile.label)
    }

    required init?(coder: NSCoder) { return nil }

    func showTrustRequest(for profile: WorkspaceConfig.Tile) {
        guard trustPanel.isHidden else { return }
        trustText.stringValue = "Trust the desktop at \(profile.host ?? ""):\(profile.port ?? 3389)? Sheprdr will remember it for future connections."
        trustPanel.isHidden = false
        status.stringValue = "First connection"
        primary.title = "Cancel"
    }

    func hideTrustRequest() { trustPanel.isHidden = true }

    func showPasteError(_ message: String?) {
        pasteError.stringValue = message ?? ""
        pasteError.isHidden = message == nil
    }

    func showConnecting() {
        needsRDPSignIn = false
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
        if status.stringValue != message { status.stringValue = message }
        if primary.title != "Disconnect" { primary.title = "Disconnect" }
    }

    func showEnded(_ result: NativeDesktopStatus) {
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
    }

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

}
#endif
