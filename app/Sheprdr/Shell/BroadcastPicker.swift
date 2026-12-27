#if canImport(CSheprdrRDP)
import AppKit

@MainActor
final class BroadcastPicker: NSStackView {
    override var isFlipped: Bool { true }

    private let start: NSButton
    private var choices: [(NSButton, DesktopInputTarget)] = []
    private var selection: [DesktopInputTarget] {
        choices.compactMap { button, target in button.state == .on ? target : nil }
    }

    init(window: NSWindow, desktops: [(WorkspaceConfig.Tile, DesktopInputTarget)],
         submit: @escaping ([DesktopInputTarget]) -> Void) {
        let alert = NSAlert()
        alert.messageText = "Broadcast Input"
        alert.informativeText = desktops.count < 2
            ? "Connect at least two desktops and make both visible in this window, then reopen Broadcast Mode."
            : "Choose at least two visible desktops. Each will receive your keystrokes and pasted content, including passwords. Press Esc to stop."
        let cancel = alert.addButton(withTitle: "Cancel")
        start = alert.addButton(withTitle: "Start Broadcast")
        start.isEnabled = false
        start.hasDestructiveAction = true
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        for (tile, target) in desktops {
            let button = NSButton(checkboxWithTitle: tile.label, target: self, action: #selector(updateSelection))
            let port = tile.kind == .moonlight ? 47989 : tile.port ?? 3389
            let identity = "\(tile.id)  ·  \(DesktopDiscovery.urlHost(tile.host ?? "")):\(port)"
            button.setAccessibilityLabel("\(tile.label), \(identity)")
            button.toolTip = "\(tile.label)\n\(identity)"
            button.cell?.lineBreakMode = .byTruncatingTail
            button.widthAnchor.constraint(equalToConstant: 324).isActive = true
            let detail = NSTextField(labelWithString: identity)
            detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            detail.textColor = .secondaryLabelColor
            detail.lineBreakMode = .byTruncatingMiddle
            detail.toolTip = button.toolTip
            let row = NSStackView(views: [button, detail])
            row.orientation = .vertical
            row.alignment = .trailing
            row.spacing = 1
            detail.widthAnchor.constraint(equalTo: button.widthAnchor, constant: -18).isActive = true
            addArrangedSubview(row)
            choices.append((button, target))
        }
        setFrameSize(fittingSize)
        let maxHeight: CGFloat = 232
        if frame.height > maxHeight {
            let gutter = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: frame.width + gutter, height: maxHeight))
            scroll.hasVerticalScroller = true
            scroll.drawsBackground = false
            scroll.documentView = self
            alert.accessoryView = scroll
        } else if !desktops.isEmpty {
            alert.accessoryView = self
        }
        alert.window.defaultButtonCell = cancel.cell as? NSButtonCell
        alert.beginSheetModal(for: window) { [self] response in
            if response == .alertSecondButtonReturn, selection.count >= 2 { submit(selection) }
        }
        // NSAlert clears Escape when making Cancel the default during presentation.
        cancel.keyEquivalent = "\u{1b}"
    }

    required init?(coder: NSCoder) { return nil }

    @objc private func updateSelection() { start.isEnabled = selection.count >= 2 }
}
#endif
