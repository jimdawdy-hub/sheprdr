#if canImport(CSheprdrRDP)
import AppKit

@MainActor
final class BroadcastPicker: NSStackView {
    private let start: NSButton
    private var choices: [(NSButton, DesktopInputTarget)] = []
    private var selection: [DesktopInputTarget] {
        choices.compactMap { button, target in button.state == .on ? target : nil }
    }

    init(window: NSWindow, desktops: [(WorkspaceConfig.Tile, DesktopInputTarget)],
         submit: @escaping ([DesktopInputTarget]) -> Void) {
        let alert = NSAlert()
        alert.messageText = "Broadcast Input"
        alert.informativeText = "Choose at least two visible desktops. Each will receive your keystrokes and pasted content, including passwords. Press Esc to stop."
        alert.addButton(withTitle: "Cancel")
        start = alert.addButton(withTitle: "Start Broadcast")
        start.isEnabled = false
        start.hasDestructiveAction = true
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        for (tile, target) in desktops {
            let button = NSButton(checkboxWithTitle: tile.label, target: self, action: #selector(updateSelection))
            addArrangedSubview(button)
            choices.append((button, target))
        }
        setFrameSize(fittingSize)
        alert.accessoryView = self
        alert.beginSheetModal(for: window) { [self] response in
            if response == .alertSecondButtonReturn, selection.count >= 2 { submit(selection) }
        }
    }

    required init?(coder: NSCoder) { return nil }

    @objc private func updateSelection() { start.isEnabled = selection.count >= 2 }
}
#endif
