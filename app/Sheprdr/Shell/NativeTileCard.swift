#if canImport(CSheprdrRDP)
import AppKit

@MainActor
final class NativeTileCard: NSStackView {
    private(set) var tile: WorkspaceConfig.Tile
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
    let removeButton = NSButton(title: "Remove", target: nil, action: nil)
    private let pending = NSTextField(labelWithString: "Applies on reconnect")
    private let heading: NSTextField

    func updateProfile(_ profile: WorkspaceConfig.Tile, pendingReconnect: Bool) {
        tile = profile
        heading.stringValue = profile.label
        pending.isHidden = !pendingReconnect
        focusButton.setAccessibilityLabel("Focus " + profile.label)
        clipboardStatus.isHidden = profile.sshTarget == nil
        sendClipboard.isHidden = profile.sshTarget == nil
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
        updateProfile(tile, pendingReconnect: false)
        setAccessibilityLabel(tile.label)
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

}
#endif
