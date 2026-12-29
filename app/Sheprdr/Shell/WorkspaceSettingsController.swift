import AppKit
import AVFoundation
import Security

/// Keep a one-use password or a pending Keychain save scoped to the original connection.
struct PendingRDPLogins {
    private var entries: [String: (tile: WorkspaceConfig.Tile, password: String, remember: Bool)] = [:]

    mutating func remember(_ password: String?, for tile: WorkspaceConfig.Tile, saveAfterTrust: Bool = false) {
        entries[tile.id] = nil
        guard tile.kind == .rdp, let password, !password.isEmpty, tile.username != nil else { return }
        entries[tile.id] = (tile, password, saveAfterTrust)
    }

    mutating func take(for tile: WorkspaceConfig.Tile) -> (username: String?, password: String?, remember: Bool)? {
        guard let entry = entries.removeValue(forKey: tile.id), entry.tile.hasSameRDPLogin(as: tile) else { return nil }
        return (tile.username, entry.password, entry.remember)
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
#if canImport(CSheprdrRDP)
    var microphone: MicrophoneSharing?
    var camera: CameraSharing?
    private weak var previewButton: NSButton?
    private weak var previewView: NSView?
    private var mediaKeys: [MediaCommand: NSTextField] = [:]
    private weak var testButton: NSButton?
    private weak var inputLevel: NSLevelIndicator?
#endif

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

    func takeRDPCredentials(for tile: WorkspaceConfig.Tile) -> (username: String?, password: String?, remember: Bool)? {
        transient.take(for: tile)
    }

    func showVMSetup(address: String? = nil, profileID: String? = nil) {
        editor?.stop()
        let editor = WorkspaceSettingsProfileEditor(store: store, address: address, profileID: profileID) { [weak self] config, tile, pending in
            self?.transient.remember(pending?.password, for: tile, saveAfterTrust: pending?.remember == true)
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
#if canImport(CSheprdrRDP)
        if let microphone {
            let saved = microphone.shortcuts
            for command in MediaCommand.allCases {
                let field = NSTextField(string: saved[command] ?? "")
                field.placeholderString = "Unassigned"
                mediaKeys[command] = field
                form.row(command.rawValue, field, labelWidth: 192)
            }
            form.note("Media shortcuts apply on this Mac. Leave a shortcut blank to clear it.")
        }
#endif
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

#if canImport(CSheprdrRDP)
    func showAudioVideo() {
        guard let microphone else { return }
        editor?.stop()
        editor = nil
        microphone.stopTest()
        camera?.stopPreview()
        let form = SettingsForm()
        func option(_ title: String, _ key: ReferenceWritableKeyPath<MicrophoneSharing, Bool>) {
            let button = NSButton(checkboxWithTitle: title, target: self, action: #selector(changeMicrophoneOption(_:)))
            button.state = microphone[keyPath: key] ? .on : .off
            button.cell?.representedObject = key
            form.addArrangedSubview(button)
        }
        option("Enable microphone sharing on new RDP connections", \.enabled)
        form.note("Reconnect open desktops after changing this setting. Click a desktop’s microphone to approve sharing. Turning this off stops sharing immediately.")
        let picker = microphone.devicePicker(for: nil)
        picker.target = self
        picker.action = #selector(selectDefaultMicrophone(_:))
        form.row("Microphone", picker)
        form.note("Changing the active input stops sharing. Choose a different input for a desktop in its More menu. Your Mac’s output device controls playback.")
        let meter = NSLevelIndicator()
        meter.levelIndicatorStyle = .continuousCapacity
        meter.minValue = 0
        meter.maxValue = 1
        meter.warningValue = 0.8
        meter.criticalValue = 0.95
        form.row("Input level", meter)
        inputLevel = meter
        let button = NSButton(title: "Test Microphone", target: self, action: #selector(toggleMicrophoneTest))
        form.addArrangedSubview(button)
        testButton = button
        form.note("Stop sharing before testing. Only this Mac receives test audio. The test stops when you leave this tab.")
        option("Stop sharing when I switch desktops or apps", \.stopOnFocusLoss)
        option("Stop sharing when the desktop is hidden", \.stopWhenHidden)
        if let camera { addCameraSettings(camera, to: form) }
        present(tab: 4, title: "Audio & Video", body: form)
        updateMicrophoneTest()
        updateCameraPreview()
    }

    private func addCameraSettings(_ camera: CameraSharing, to form: SettingsForm) {
        func option(_ title: String, _ key: ReferenceWritableKeyPath<CameraSharing, Bool>) {
            let button = NSButton(checkboxWithTitle: title, target: self, action: #selector(changeCameraOption(_:)))
            button.state = camera[keyPath: key] ? .on : .off
            button.cell?.representedObject = key
            form.addArrangedSubview(button)
        }
        let divider = NSBox()
        divider.boxType = .separator
        form.full(divider)
        option("Enable camera sharing on new RDP connections", \.enabled)
        form.note("Reconnect after enabling. Click the camera on a Windows desktop to share. On Linux xrdp, start the Sheprdr Camera receiver first. Turning this off stops sharing immediately.")
        let device = camera.devicePicker(for: nil)
        device.target = self
        device.action = #selector(selectDefaultCamera(_:))
        form.row("Camera", device)
        let quality = camera.qualityPicker(for: nil)
        quality.target = self
        quality.action = #selector(selectCameraQuality(_:))
        form.row("Camera quality", quality)
        form.note("Choose a camera and quality per desktop under More → Select Camera. Changing an active choice stops sharing.")
        option("Stop camera when I switch desktops or apps", \.stopOnFocusLoss)
        option("Stop camera when the desktop is hidden", \.stopWhenHidden)
        let button = NSButton(title: "Preview Camera", target: self, action: #selector(toggleCameraPreview))
        previewButton = button
        form.addArrangedSubview(button)
        form.note("Only this Mac sees the preview. It stops when you leave this tab.")
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        view.wantsLayer = true
        view.widthAnchor.constraint(equalToConstant: 320).isActive = true
        view.heightAnchor.constraint(equalToConstant: 180).isActive = true
        form.addArrangedSubview(view)
        previewView = view
    }

    @objc private func changeCameraOption(_ sender: NSButton) {
        guard let key = sender.cell?.representedObject as? ReferenceWritableKeyPath<CameraSharing, Bool> else { return }
        camera?[keyPath: key] = sender.state == .on
    }

    @objc private func selectDefaultCamera(_ picker: NSPopUpButton) {
        camera?.selectItem(picker, for: nil)
    }

    @objc private func selectCameraQuality(_ picker: NSPopUpButton) {
        camera?.setQuality(picker.selectedItem?.representedObject as? CameraQuality, for: nil)
    }

    @objc private func toggleCameraPreview() {
        guard let camera else { return }
        if camera.previewing { return camera.stopPreview() }
        guard let device = camera.device(for: nil) else { return camera.onProblem(.device) }
        camera.startPreview(device)
    }

    func updateCameraPreview() {
        guard let camera, let previewButton, let previewView else { return }
        previewButton.isEnabled = camera.owner == nil
        previewButton.title = camera.previewing ? "Stop Preview" : "Preview Camera"
        previewView.isHidden = !camera.previewing
        guard let preview = (camera.input as? MacCamera)?.previewLayer, let layer = previewView.layer,
              preview.superlayer !== layer else { return }
        preview.frame = previewView.bounds
        preview.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer.addSublayer(preview)
    }

    @objc private func changeMicrophoneOption(_ sender: NSButton) {
        guard let key = sender.cell?.representedObject as? ReferenceWritableKeyPath<MicrophoneSharing, Bool> else { return }
        microphone?[keyPath: key] = sender.state == .on
    }

    @objc private func selectDefaultMicrophone(_ picker: NSPopUpButton) {
        microphone?.selectItem(picker, for: nil)
    }

    @objc private func toggleMicrophoneTest() {
        guard let microphone else { return }
        if microphone.testing { return microphone.stopTest() }
        guard let device = microphone.device(for: nil) else { return microphone.onProblem(.device) }
        microphone.startTest(device) { [weak self] level in self?.inputLevel?.doubleValue = level }
    }

    func updateMicrophoneTest() {
        guard let microphone, let testButton else { return }
        testButton.isEnabled = microphone.owner == nil
        testButton.title = microphone.testing ? "Stop Test" : "Test Microphone"
        if !microphone.testing { inputLevel?.doubleValue = 0 }
    }

    func windowWillMiniaturize(_ notification: Notification) {
        microphone?.stopTest()
        camera?.stopPreview()
    }
#endif

    private func present(tab: Int, title: String, body: SettingsForm) {
        var titles = ["VM Setup", "Keybindings", "Integrations", "Clipboard"]
#if canImport(CSheprdrRDP)
        if microphone != nil { titles.append("Audio & Video") }
        if tab != 4 {
            microphone?.stopTest()
            camera?.stopPreview()
        }
#endif
        let tabs = NSSegmentedControl(labels: titles, trackingMode: .selectOne,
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
#if canImport(CSheprdrRDP)
        case 4: showAudioVideo()
#endif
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
#if canImport(CSheprdrRDP)
            let shortcuts = mediaKeys.mapValues(\.stringValue)
            if microphone != nil {
                let zoomKey = try WorkspaceConfig.Hotkey(zoom.stringValue, field: "Overview / Zoom")
                let macKey = try WorkspaceConfig.Hotkey(toMac.stringValue, field: "Return to Mac")
                guard let zoomBinding = NativeKeyboard.shortcut(from: zoomKey),
                      let macBinding = NativeKeyboard.shortcut(from: macKey) else { throw CompanionLaunchError.invalidConfig }
                var router = NativeInputRouter(zoom: zoomBinding, mac: macBinding, numberShortcuts: numberShortcuts.state == .on)
                try router.setMediaShortcuts(shortcuts)
            }
#endif
            let config = try store.save(zoomHotkey: zoom.stringValue, macHotkey: toMac.stringValue,
                                        numberShortcuts: numberShortcuts.state == .on)
#if canImport(CSheprdrRDP)
            microphone?.shortcuts = shortcuts
#endif
            onSave(config)
            keyStatus.stringValue = "Keybindings saved."
        } catch { keyStatus.stringValue = error.localizedDescription }
    }

    @objc private func closeWindow() { window.close() }

    func windowWillClose(_ notification: Notification) {
#if canImport(CSheprdrRDP)
        microphone?.stopTest()
        camera?.stopPreview()
#endif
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
    func row(_ title: String, _ field: NSView, labelWidth: CGFloat = 119) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.alignment = .right
        label.widthAnchor.constraint(equalToConstant: labelWidth).isActive = true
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
