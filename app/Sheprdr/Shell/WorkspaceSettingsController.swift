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
    var savePassword: ((String, WorkspaceConfig.Tile, String) -> OSStatus)?
    private let zoom = NSTextField()
    private let toMac = NSTextField()
    private let numberShortcuts = NSButton(checkboxWithTitle: "Use ⌘1 through ⌘9 to focus desktops", target: nil, action: nil)
    private let keyStatus = NSTextField(wrappingLabelWithString: "")
    private let cotalEnabled = NSButton(checkboxWithTitle: "Enable Cotal", target: nil, action: nil)
    private let cotalPath = NSTextField()
    private let cotalSpace = NSTextField()
    private let cotalStatus = NSTextField(wrappingLabelWithString: "")
    private var clipboardButtons: [(mode: String, button: NSButton)] = []
    private let clipboardStatus = NSTextField(wrappingLabelWithString: "")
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
        editor.savePassword = savePassword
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
        numberShortcuts.identifier = .init("keys.numberShortcuts")
        numberShortcuts.state = store.config.window.numberShortcuts ? .on : .off
        keyStatus.stringValue = ""
        form.row("Overview / Zoom", zoom)
        form.row("Return to Mac", toMac)
        form.addArrangedSubview(numberShortcuts)
        form.row("Detach Moonlight", NSTextField(labelWithString: "Control + Option + Shift + Q (reserved)"))
        form.note("Enter modifiers and a key, for example ctrl+opt+shift+z.")
        let save = NSButton(title: "Save Keybindings", target: self, action: #selector(saveKeys))
        save.identifier = .init("keys.save")
        form.addArrangedSubview(save)
        form.full(keyStatus)
        present(tab: 1, title: "Keybindings", body: form)
    }

    func showIntegrations() {
        editor?.stop()
        editor = nil
        let form = SettingsForm()
        cotalEnabled.state = store.config.cotal.enabled ? .on : .off
        cotalPath.stringValue = store.config.cotal.executablePath
        cotalSpace.stringValue = store.config.cotal.space
        cotalEnabled.identifier = .init("cotal.enabled")
        cotalPath.identifier = .init("cotal.executable")
        cotalSpace.identifier = .init("cotal.space")
        cotalStatus.stringValue = ""
        form.addArrangedSubview(cotalEnabled)
        form.note("Run the Cotal watcher to show live agent status in the sidebar and on assigned desktops.")
        form.row("Executable", cotalPath)
        form.row("Space", cotalSpace)
        form.note("Enter the full path to your trusted Cotal executable. Paths beginning with ~/ are supported.")
        let save = NSButton(title: "Save Integrations", target: self, action: #selector(saveIntegrations))
        save.identifier = .init("cotal.save")
        form.addArrangedSubview(save)
        form.full(cotalStatus)
        present(tab: 2, title: "Integrations", body: form)
    }

    func showClipboard() {
        editor?.stop()
        editor = nil
        let form = SettingsForm()
        let choices = [
            ("focused", "Focused", "Share new copies between this Mac and the desktop receiving keyboard input."),
            ("shared", "Shared", "Share new copies with every connected desktop that supports clipboard sharing. Copies from one guest can reach the others."),
            ("mac_to_guest", "Mac → Guest", "Send new Mac copies to all connected desktops with clipboard access. Guest copies stay on the original desktop."),
            ("none", "None", "Keep clipboards private. Block automatic sharing, direct paste from this Mac and Broadcast paste. Copy and paste still work within each desktop.")
        ]
        clipboardButtons = choices.map { mode, title, detail in
            let button = NSButton(radioButtonWithTitle: title, target: self, action: #selector(selectClipboardMode(_:)))
            button.identifier = .init("clipboard.\(mode)")
            button.state = mode == store.config.clipboard.mode ? .on : .off
            button.setAccessibilityHelp(detail)
            form.addArrangedSubview(button)
            form.note(detail)
            return (mode, button)
        }
        let save = NSButton(title: "Save Clipboard", target: self, action: #selector(saveClipboard))
        save.identifier = .init("clipboard.save")
        form.addArrangedSubview(save)
        clipboardStatus.stringValue = ""
        form.full(clipboardStatus)
        form.note("RDP shares text and images natively when the host allows clipboard redirection. Sunshine needs an SSH helper for automatic text sharing. Use ⌘V to paste Mac text directly without SSH.")
        form.note("Use Ctrl+C and Ctrl+V inside Windows and Linux apps. Many Linux terminals use Ctrl+Shift+C and Ctrl+Shift+V. Use ⇧⌘V to paste Mac text into an RDP terminal.")
        form.note("Broadcast Input sends your paste to every selected desktop. Press Esc to stop broadcasting.")
        present(tab: 3, title: "Clipboard", body: form)
    }

    @objc private func selectClipboardMode(_ sender: NSButton) {
        for choice in clipboardButtons {
            choice.button.state = choice.button === sender ? .on : .off
        }
        clipboardStatus.stringValue = ""
    }

    @objc private func saveClipboard() {
        guard let choice = clipboardButtons.first(where: { $0.button.state == .on }) else { return }
        do {
            let updated = try store.save(clipboardMode: choice.mode)
            onSave(updated)
            clipboardStatus.stringValue = "Clipboard settings saved."
        } catch {
            if let active = clipboardButtons.first(where: { $0.mode == store.config.clipboard.mode }) {
                selectClipboardMode(active.button)
            }
            clipboardStatus.stringValue = error.localizedDescription
        }
    }

    private func present(tab: Int, title: String, body: SettingsForm) {
        let tabs = NSSegmentedControl(labels: ["VM Setup", "Keybindings", "Integrations", "Clipboard"], trackingMode: .selectOne,
                                     target: self, action: #selector(switchTab(_:)))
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
        case 1: showKeybindings()
        case 2: showIntegrations()
        case 3: showClipboard()
        default: showVMSetup()
        }
    }

    @objc private func saveIntegrations() {
        do {
            let updated = try store.saveCotal(enabled: cotalEnabled.state == .on,
                                               executable: cotalPath.stringValue, space: cotalSpace.stringValue)
            onSave(updated)
            cotalStatus.stringValue = "Integrations saved."
        } catch { cotalStatus.stringValue = error.localizedDescription }
    }

    @objc private func saveKeys() {
        do {
            let config = try store.save(zoomHotkey: zoom.stringValue, macHotkey: toMac.stringValue,
                                        numberShortcuts: numberShortcuts.state == .on)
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

/// A native, scrollable form shared by Settings pages.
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
