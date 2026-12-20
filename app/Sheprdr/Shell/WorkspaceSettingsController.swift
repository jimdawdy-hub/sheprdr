import AppKit
import Security

/// A password entered in Setup without opting into Keychain belongs to one connection only.
struct PendingRDPLogins {
    private struct Entry {
        let host: String?
        let port: Int?
        let username: String
        let password: String
        let certificate: String?
    }
    private var entries: [String: Entry] = [:]

    mutating func remember(_ password: String?, for tile: WorkspaceConfig.Tile) {
        entries[tile.id] = nil
        guard tile.kind == .rdp, let password, !password.isEmpty, let username = tile.username else { return }
        entries[tile.id] = Entry(host: tile.host, port: tile.port, username: username,
                                 password: password, certificate: tile.normalizedCertificateSHA256)
    }

    mutating func take(for tile: WorkspaceConfig.Tile) -> (username: String?, password: String?)? {
        guard let entry = entries.removeValue(forKey: tile.id), tile.kind == .rdp,
              entry.host == tile.host, entry.port == tile.port, entry.username == tile.username,
              entry.certificate == tile.normalizedCertificateSHA256 else { return nil }
        return (entry.username, entry.password)
    }
}

@MainActor
final class WorkspaceSettingsController: NSObject, NSWindowDelegate {
    let window: NSWindow
    private let store: WorkspaceSettingsStore
    private let onSave: (WorkspaceConfig) -> Void
    private let zoom = NSTextField()
    private let toMac = NSTextField()
    private let keyStatus = NSTextField(wrappingLabelWithString: "")
    private let clipboardStatus = NSTextField(wrappingLabelWithString: "")
    private var clipboardButtons: [(mode: WorkspaceConfig.Clipboard.Mode, button: NSButton)] = []
    private lazy var clipboardHelp = ClipboardHelp.makeWindow()
    private var editor: WorkspaceSettingsProfileEditor?
    private var transient = PendingRDPLogins()

    init(store: WorkspaceSettingsStore, onSave: @escaping (WorkspaceConfig) -> Void) {
        _ = NSApplication.shared
        self.store = store
        self.onSave = onSave
        self.window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 610, height: 590),
                               styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.minSize = CGSize(width: 450, height: 340)
        window.collectionBehavior.insert(.fullScreenAuxiliary)
        window.center()
    }

    func takeRDPCredentials(for tile: WorkspaceConfig.Tile) -> (username: String?, password: String?)? {
        transient.take(for: tile)
    }

    func showVMSetup(address: String? = nil, profileID: String? = nil) {
        editor?.stop()
        let editor = WorkspaceSettingsProfileEditor(store: store, address: address, profileID: profileID) { [weak self] config, tile, password in
            self?.transient.remember(password, for: tile)
            self?.onSave(config)
        }
        self.editor = editor
        present(tab: 0, title: "VM Setup", body: editor.form)
    }

    func showKeybindings() {
        editor?.stop()
        editor = nil
        let form = SettingsForm()
        zoom.stringValue = store.config.window.zoomHotkey.displayString
        toMac.stringValue = store.config.window.macHotkey.displayString
        zoom.identifier = .init("keys.zoom")
        toMac.identifier = .init("keys.mac")
        keyStatus.stringValue = ""
        form.row("Overview / Zoom", zoom)
        form.row("Return to Mac", toMac)
        form.row("Detach Moonlight", NSTextField(labelWithString: "Control + Option + Shift + Q (reserved)"))
        form.note("Enter modifiers and a key, for example ctrl+opt+shift+z.")
        let save = NSButton(title: "Save Keybindings", target: self, action: #selector(saveKeys))
        save.identifier = .init("keys.save")
        form.addArrangedSubview(save)
        form.full(keyStatus)
        present(tab: 1, title: "Keybindings", body: form)
    }

    func showClipboard() {
        editor?.stop()
        editor = nil
        let form = SettingsForm()
        let choices: [(WorkspaceConfig.Clipboard.Mode, String, String)] = [
            (.shared, "Shared", "Share new text between the Mac and all guests with a connected clipboard helper, including guest to guest."),
            (.macToGuest, "Mac → Guest", "Send new Mac text to guests with a connected helper. Text copied in a guest stays there."),
            (.disabled, "None (disabled)", "Keep each clipboard separate. Copy and paste still work within each desktop."),
        ]
        clipboardButtons = choices.map { mode, title, detail in
            let button = NSButton(radioButtonWithTitle: title, target: self, action: #selector(changeClipboardMode(_:)))
            button.identifier = .init("clipboard." + mode.rawValue)
            button.setAccessibilityHelp(detail)
            form.addArrangedSubview(button)
            form.note(detail)
            return (mode, button)
        }
        refreshClipboardSelection()
        form.full(clipboardStatus)
        if !store.config.tiles.contains(where: { $0.sshTarget != nil }) {
            form.note("No guest has Clipboard SSH configured. You can still paste Mac text directly into a focused guest in Shared or Mac → Guest mode.")
        }
        form.addArrangedSubview(NSButton(title: "Clipboard Help", target: self, action: #selector(showClipboardHelp)))
        form.note("Many Linux terminals use Ctrl–Shift–C to copy and Ctrl–Shift–V to paste. Use ⌘–Shift–C or ⌘–Shift–V where your app lists them. To paste Mac text into a guest, press ⌘–V, or ⌘–Shift–V for an RDP terminal.")
        present(tab: 2, title: "Clipboard", body: form)
    }

    private func refreshClipboardSelection() {
        let mode = store.config.clipboard.mode
        for choice in clipboardButtons {
            choice.button.state = choice.mode == mode ? .on : .off
        }
        clipboardStatus.stringValue = mode == .focused
            ? "Your existing profile shares only with the focused guest. Choose a mode above to change it."
            : ""
        clipboardStatus.isHidden = clipboardStatus.stringValue.isEmpty
    }

    @objc private func changeClipboardMode(_ sender: NSButton) {
        guard let mode = clipboardButtons.first(where: { $0.button === sender })?.mode else { return }
        do {
            let updated = try store.save(clipboardMode: mode)
            refreshClipboardSelection()
            onSave(updated)
        } catch {
            refreshClipboardSelection()
            clipboardStatus.stringValue = error.localizedDescription
            clipboardStatus.isHidden = false
        }
    }

    @objc func showClipboardHelp() { clipboardHelp.makeKeyAndOrderFront(nil) }

    private func present(tab: Int, title: String, body: SettingsForm) {
        let tabs = NSSegmentedControl(labels: ["VM Setup", "Keybindings", "Clipboard"], trackingMode: .selectOne,
                                     target: self, action: #selector(switchTab(_:)))
        tabs.identifier = .init("settings.tabs")
        tabs.selectedSegment = tab
        let done = NSButton(title: "Done", target: self, action: #selector(closeWindow))
        let header = NSStackView(views: [tabs, NSView(), done])
        let scroll = body.scrollView()
        let page = NSStackView(views: [header, scroll])
        page.orientation = .vertical
        page.alignment = .leading
        page.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        page.spacing = 12
        header.setContentHuggingPriority(.required, for: .vertical)
        header.widthAnchor.constraint(equalTo: page.widthAnchor, constant: -32).isActive = true
        scroll.widthAnchor.constraint(equalTo: header.widthAnchor).isActive = true
        window.title = title
        window.contentView = page
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func switchTab(_ tabs: NSSegmentedControl) {
        switch tabs.selectedSegment {
        case 0: showVMSetup()
        case 1: showKeybindings()
        case 2: showClipboard()
        default: break
        }
    }

    @objc private func saveKeys() {
        do {
            let config = try store.save(zoomHotkey: zoom.stringValue, macHotkey: toMac.stringValue)
            onSave(config)
            keyStatus.stringValue = "Keybindings saved."
        } catch { keyStatus.stringValue = error.localizedDescription }
    }

    @objc private func closeWindow() { window.close() }

    func windowWillClose(_ notification: Notification) {
        editor?.stop()
        editor = nil
        window.contentView = nil
    }
}

/// A native, scrollable form shared by Settings and Help.
@MainActor
final class SettingsForm: NSStackView {
    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8
    }

    required init?(coder: NSCoder) { return nil }

    @discardableResult
    func row(_ title: String, _ field: NSView) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.alignment = .right
        label.widthAnchor.constraint(equalToConstant: 119).isActive = true
        field.setAccessibilityLabel(title)
        let line = NSStackView(views: [label, field])
        line.alignment = .centerY
        line.distribution = .fill
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        full(line)
        return line
    }

    func full(_ view: NSView) {
        addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }

    func note(_ text: String) {
        let label = NSTextField(wrappingLabelWithString: text)
        label.textColor = .secondaryLabelColor
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        full(label)
    }

    func scrollView() -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let document = FlippedSettingsDocument()
        scroll.documentView = document
        document.translatesAutoresizingMaskIntoConstraints = false
        translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(self)
        NSLayoutConstraint.activate([
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 3),
            trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -6),
            topAnchor.constraint(equalTo: document.topAnchor, constant: 3),
            bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -6),
        ])
        return scroll
    }
}

private final class FlippedSettingsDocument: NSView {
    override var isFlipped: Bool { true }
}
