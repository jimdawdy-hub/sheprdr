#if canImport(CSheprdrRDP)
import AppKit

/// Follows one card through profile edits, reconnects and changes in visibility.
@MainActor
final class TileHostActions: NSObject, NSMenuItemValidation {
    private weak var card: NativeTileCard?
    private let operations: HostOperations
    private var profile: WorkspaceConfig.Tile
    private var target: DesktopInputTarget?
    private var poll: Task<Void, Never>?
    private var nextPoll: TimeInterval?
    private var revision = 0
    private weak var sheet: NSWindow?
    private var operation: Task<Void, Never>?
    private var dismissal: Task<Void, Never>?

    init(card: NativeTileCard, operations: HostOperations) {
        self.card = card
        self.operations = operations
        profile = card.tile
        super.init()
        card.onFiles = { [weak self] files in self?.upload(files) }
    }

    deinit {
        poll?.cancel()
        operation?.cancel()
        dismissal?.cancel()
    }

    func update(profile: WorkspaceConfig.Tile, target: DesktopInputTarget?, visible: Bool, now: TimeInterval) {
        guard card != nil else { return }
        if self.profile != profile || self.target != target {
            let old = self.profile
            if self.target != target || old.id != profile.id || old.kind != profile.kind ||
               old.host != profile.host || old.port != profile.port || old.username != profile.username ||
               old.sshTarget != profile.sshTarget || old.uploadDirectory != profile.uploadDirectory {
                invalidate()
            } else if old.wakeMAC != profile.wakeMAC {
                revision += 1
            }
            self.profile = profile
            self.target = target
        }
        guard visible, target?.id == profile.id, profile.telemetry == true, let ssh = profile.sshTarget else {
            pauseTelemetry()
            return
        }
        guard poll == nil, now >= (nextPoll ?? now) else { return }
        nextPoll = now + 10
        poll = Task { [weak self, operations] in
            do {
                let metrics = try await operations.telemetry(target: ssh)
                guard !Task.isCancelled else { return }
                self?.show(metrics)
            } catch {
                guard !Task.isCancelled else { return }
                self?.card?.showTelemetry("Stats unavailable", detail: error.localizedDescription)
            }
            self?.poll = nil
        }
    }

    func stop() {
        invalidate()
        card?.onFiles = nil
        card = nil
    }

    private func invalidate() {
        revision += 1
        pauseTelemetry()
        if let sheet {
            self.sheet = nil
            sheet.sheetParent?.endSheet(sheet, returnCode: .cancel)
        }
        if operation != nil || dismissal != nil { present(nil) }
        operation?.cancel()
        operation = nil
        dismissal?.cancel()
        dismissal = nil
    }

    private func pauseTelemetry() {
        guard nextPoll != nil else { return }
        poll?.cancel()
        poll = nil
        nextPoll = nil
        card?.showTelemetry(nil, detail: nil)
    }

    private func show(_ metrics: HostTelemetry) {
        let memory = Int((Double(metrics.memoryUsedMiB) * 100 / Double(metrics.memoryTotalMiB)).rounded())
        let cpu = "CPU \(metrics.cpuPercent)%"
        var brief = [cpu, "RAM \(memory)%"]
        var detail = [cpu, "RAM \(metrics.memoryUsedMiB) / \(metrics.memoryTotalMiB) MiB (\(memory)%)"]
        if let load = metrics.gpuPercent {
            brief.append("GPU \(load)%")
            detail.append("GPU \(load)%")
        }
        if let temperature = metrics.gpuTemperatureC { detail.append("GPU temperature \(temperature) °C") }
        if let used = metrics.vramUsedMiB, let total = metrics.vramTotalMiB {
            detail.append("VRAM \(used) / \(total) MiB")
        }
        card?.showTelemetry(brief.joined(separator: " · "), detail: detail.joined(separator: "\n"))
    }

    func append(to menu: NSMenu) {
        guard card != nil, profile.sshTarget != nil || profile.wakeMAC != nil else { return }
        if menu.items.last?.isSeparatorItem == false { menu.addItem(.separator()) }
        func add(_ title: String, _ selector: Selector) {
            let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: "")
            item.target = self
            item.tag = revision
        }
        if profile.sshTarget != nil {
            add("Open SSH in Terminal", #selector(openSSH(_:)))
            add("Restart Remote Desktop Service…", #selector(restart(_:)))
        }
        if profile.wakeMAC != nil { add("Wake-on-LAN", #selector(wake(_:))) }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        card != nil && menuItem.tag == revision && operation == nil && sheet == nil
    }

    @objc private func openSSH(_ item: NSMenuItem) {
        guard validateMenuItem(item), let ssh = profile.sshTarget else { return }
        run("Opening Terminal…", success: "SSH opened in Terminal") { try await $0.openTerminal(target: ssh) }
    }

    @objc private func wake(_ item: NSMenuItem) {
        guard validateMenuItem(item), let mac = profile.wakeMAC else { return }
        run("Sending wake packet…", success: "Wake packet sent") { try await $0.wake(mac: mac) }
    }

    @objc private func restart(_ item: NSMenuItem) {
        guard validateMenuItem(item), let ssh = profile.sshTarget else { return }
        let service: HostService = profile.kind == .rdp ? .xrdp : .sunshine
        let name = service == .xrdp ? "xrdp" : "Sunshine"
        let warning = service == .xrdp
            ? "This restarts Linux xrdp only. Windows and GNOME Remote Desktop are unsupported."
            : "This restarts the sunshine user service."
        let detail = "\(warning) Active sessions on \(profile.host ?? profile.label) may disconnect."
        confirm("Restart \(name) on \(ssh)?", detail: detail, button: "Restart") { controller in
            controller.run("Restarting \(name)…", success: "\(name) restarted") {
                try await $0.restart(service, target: ssh)
            }
        }
    }

    private func upload(_ files: [URL]) {
        guard !files.isEmpty, target?.id == profile.id, operation == nil, sheet == nil else { return }
        guard let ssh = profile.sshTarget else {
            finish("Add an SSH target to send files", link: true)
            return
        }
        let directory = profile.uploadDirectory ?? WorkspaceProfile.defaultUploadDirectory
        let count = files.count == 1 ? "1 file" : "\(files.count) files"
        let detail = "Use the existing folder \(directory). Only completed uploads replace files with matching names. " +
            "An interrupted upload can leave a hidden partial file."
        operation = Task { [weak self] in
            let selected: [HostOperations.UploadIdentity]
            do {
                selected = try await HostOperations.uploadIdentities(files)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.operation = nil
                self.finish(error.localizedDescription)
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.operation = nil
            self.confirm("Upload \(count) to \(ssh)?", detail: detail, button: "Upload") { controller in
                controller.run("Uploading 0 of \(files.count)", success: "Uploaded \(count)") { [weak card = controller.card] ops in
                    try await ops.upload(files: files, to: ssh, directory: directory, expected: selected) { done, total in
                        guard !Task.isCancelled else { return }
                        card?.showTransfer("Uploading \(done) of \(total)")
                    }
                }
            }
        }
    }

    private func confirm(_ title: String, detail: String, button: String,
                         perform: @escaping (TileHostActions) -> Void) {
        guard let owner = card?.window, owner.attachedSheet == nil, sheet == nil, operation == nil else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: button).hasDestructiveAction = true
        let prompt = alert.window
        sheet = prompt
        alert.beginSheetModal(for: owner) { [weak self, weak prompt] response in
            guard let self, let prompt, self.sheet === prompt else { return }
            self.sheet = nil
            if response == .alertSecondButtonReturn { perform(self) }
        }
    }

    private func run(_ progress: String, success: String, perform: @escaping (HostOperations) async throws -> Void) {
        dismissal?.cancel()
        dismissal = nil
        present(progress)
        operation = Task { [weak self, operations] in
            let result: String
            do {
                try await perform(operations)
                result = success
            } catch {
                result = error.localizedDescription
            }
            guard let self, !Task.isCancelled else { return }
            self.operation = nil
            self.finish(result)
        }
    }

    private func present(_ text: String?, link: Bool = false) {
        if target == nil, card?.doctorButton.isHidden == false {
            // A failed connection already uses the video area for its diagnostic.
            card?.showPasteError(text)
        } else {
            card?.showTransfer(text, link: link)
        }
    }

    private func finish(_ message: String, link: Bool = false) {
        dismissal?.cancel()
        present(message, link: link)
        dismissal = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.present(nil)
            self?.dismissal = nil
        }
    }
}
#endif
