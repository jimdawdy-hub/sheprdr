import AppKit
import Security

@MainActor
final class WorkspaceSettingsProfileEditor: NSObject, NSTextFieldDelegate {
    typealias PendingPassword = (password: String, remember: Bool)
    let form = SettingsForm()
    private let store: WorkspaceSettingsStore
    private let onSave: (WorkspaceConfig, WorkspaceConfig.Tile, PendingPassword?) -> Void
    var savePassword: ((String, WorkspaceConfig.Tile, String) -> OSStatus)?
    private let profiles = NSPopUpButton()
    private let name = NSTextField()
    private let host = NSTextField()
    private let service = NSPopUpButton()
    private let serviceHint = NSTextField(wrappingLabelWithString: "")
    private let port = NSTextField()
    private let username = NSTextField()
    private let password = NSSecureTextField()
    private let remember = NSButton(checkboxWithTitle: "Save password in Keychain", target: nil, action: nil)
    private let trustLabel = NSTextField(labelWithString: "")
    private let forgetCertificate = NSButton()
    private let application = NSTextField()
    private let width = NSTextField()
    private let height = NSTextField()
    private let fps = NSTextField()
    private let dynamicResolution = NSButton(checkboxWithTitle: "Fit resolution to zoom, Hero and pop-out windows", target: nil, action: nil)
    private let autoReconnect = NSPopUpButton()
    private let ssh = NSTextField()
    private let telemetry = NSButton(checkboxWithTitle: "Show Linux CPU, RAM and GPU usage over SSH", target: nil, action: nil)
    private let uploadDirectory = NSTextField()
    private let wakeMAC = NSTextField()
    private let loginID = NSTextField()
    private let loginLabel = NSTextField(wrappingLabelWithString: "")
    private lazy var loginRow = NSStackView(views: [loginLabel, loginID])
    private let sessionType = NSPopUpButton()
    private let clipboardHint = NSTextField(wrappingLabelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let pair = NSButton()
    private lazy var discovery = WorkspaceSettingsDiscovery { [weak self] candidate, detected in
        self?.useCandidate(candidate, service: detected)
    }
    private var rdpRows: [NSView] = []
    private var sunshineRows: [NSView] = []
    private var profile: WorkspaceProfile
    private var usernameEdited = false
    private var task: Task<Void, Never>?
    private var lastCheck: String?

    init(store: WorkspaceSettingsStore, address: String?, profileID: String?,
         onSave: @escaping (WorkspaceConfig, WorkspaceConfig.Tile, PendingPassword?) -> Void) {
        self.store = store
        self.onSave = onSave
        if let id = profileID, let tile = store.config.tiles.first(where: { $0.id == id && $0.kind != .macAnchor }) {
            profile = WorkspaceProfile(tile: tile)
        } else if let address, let endpoint = Self.rdpEndpoint(address) {
            profile = WorkspaceProfile(host: endpoint.host)
            if let port = endpoint.port { profile.port = port }
        } else {
            profile = WorkspaceProfile()
            profile.host = address ?? ""
        }
        super.init()
        createForm()
        loadFields()
    }

    private func createForm() {
        profiles.target = self
        profiles.action = #selector(switchProfile)
        form.row("Profile", profiles)
        form.full(discovery.view)
        name.placeholderString = "Defaults to address"
        form.row("Display name", name)
        host.identifier = .init("vm.address")
        host.placeholderString = "IP address or hostname"
        host.toolTip = "For RDP, you can paste host:port or [IPv6]:port."
        form.row("Address", host)
        service.addItems(withTitles: ["RDP (Windows, GNOME, xrdp)", "Sunshine"])
        service.target = self
        service.action = #selector(switchProtocol)
        form.row("Protocol", service)
        form.full(serviceHint)

        port.widthAnchor.constraint(greaterThanOrEqualToConstant: 60).isActive = true
        port.toolTip = "Use the host’s RDP port. GNOME Remote Desktop may show 3390 for Desktop Sharing."
        username.identifier = .init("vm.username")
        password.identifier = .init("vm.password")
        username.placeholderString = #"user, DOMAIN\user or user@domain"#
        username.toolTip = "Leave blank to enter your user name when connecting."
        password.placeholderString = "Optional, or enter when connecting"
        forgetCertificate.title = "Forget Certificate"
        forgetCertificate.target = self
        forgetCertificate.action = #selector(forgetTrust)
        forgetCertificate.identifier = .init("vm.forgetCertificate")
        rdpRows = [
            form.row("RDP port", port), form.row("User name", username),
            form.row("Password", password), form.row("", remember),
            form.row("Server identity", NSStackView(views: [trustLabel, forgetCertificate])),
        ]
        pair.title = "Pair with Sunshine…"
        pair.target = self
        pair.action = #selector(startPairing)
        sunshineRows = [form.row("Sunshine app", application), form.row("Frame rate", fps), form.row("", pair)]
        width.setAccessibilityLabel("Desktop width")
        height.setAccessibilityLabel("Desktop height")
        let size = NSStackView(views: [width, NSTextField(labelWithString: "×"), height])
        size.distribution = .fill
        width.widthAnchor.constraint(equalTo: height.widthAnchor).isActive = true
        form.row("Desktop size", size)
        dynamicResolution.identifier = .init("vm.dynamicResolution")
        rdpRows.append(form.row("", dynamicResolution))
        autoReconnect.identifier = .init("vm.autoReconnect")
        autoReconnect.addItems(withTitles: ["Use workspace setting", "On", "Off"])
        form.row("Auto-reconnect", autoReconnect)

        ssh.placeholderString = "Optional SSH alias or user@host"
        loginID.placeholderString = "Optional graphical login ID"
        sessionType.addItems(withTitles: ["Protocol default (Wayland)", "X11", "Wayland"])
        form.row("SSH target", ssh)
        loginLabel.alignment = .right
        loginLabel.widthAnchor.constraint(equalToConstant: 119).isActive = true
        loginID.setContentHuggingPriority(.defaultLow, for: .horizontal)
        loginRow.alignment = .centerY
        form.full(loginRow)
        sunshineRows.append(form.row("Display system", sessionType))
        for hint in [serviceHint, clipboardHint] {
            hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            hint.textColor = .secondaryLabelColor
        }
        form.full(clipboardHint)

        telemetry.identifier = .init("vm.telemetry")
        telemetry.toolTip = "Poll this host over SSH. GPU readings require nvidia-smi."
        form.row("", telemetry)
        telemetry.setAccessibilityLabel(telemetry.title)
        uploadDirectory.identifier = .init("vm.uploadDirectory")
        uploadDirectory.placeholderString = WorkspaceProfile.defaultUploadDirectory
        uploadDirectory.toolTip = "Existing SSH folder starting with ~/ or /. Use letters, digits, dots, dashes and underscores."
        form.row("Upload folder", uploadDirectory)
        wakeMAC.identifier = .init("vm.wakeMAC")
        wakeMAC.placeholderString = "Optional MAC address, e.g. 02:00:00:00:00:01"
        wakeMAC.toolTip = "Use the network adapter’s MAC address to wake this computer on the local network."
        form.row("Wake-on-LAN", wakeMAC)

        let saveButton = NSButton(title: "Save Profile", target: self, action: #selector(save))
        saveButton.identifier = .init("vm.save")
        let actions = NSStackView(views: [
            NSButton(title: "Test Connection", target: self, action: #selector(testConnection)),
            saveButton,
        ])
        form.addArrangedSubview(actions)
        form.full(status)
        for field in [host, name, port, username, application, width, height, fps, ssh, loginID, password, uploadDirectory, wakeMAC] {
            field.delegate = self
        }
    }

    private func updateProfiles() {
        profiles.removeAllItems()
        profiles.addItem(withTitle: "New profile")
        for tile in store.config.tiles where tile.kind != .macAnchor {
            let item = NSMenuItem(title: tile.label, action: nil, keyEquivalent: "")
            item.representedObject = tile.id
            profiles.menu?.addItem(item)
            if tile.id == profile.id { profiles.select(item) }
        }
    }

    private func loadFields() {
        cancelTest()
        lastCheck = nil
        status.stringValue = ""
        updateProfiles()
        name.stringValue = profile.label
        host.stringValue = profile.host
        port.stringValue = String(profile.port)
        username.stringValue = profile.username
        usernameEdited = false
        discardPassword()
        displayTrust()
        application.stringValue = profile.app
        width.stringValue = String(profile.width)
        height.stringValue = String(profile.height)
        fps.stringValue = String(profile.fps)
        dynamicResolution.state = profile.dynamicResolution == false ? .off : .on
        autoReconnect.selectItem(at: profile.autoReconnect.map { $0 ? 1 : 2 } ?? 0)
        ssh.stringValue = profile.sshTarget
        telemetry.state = profile.telemetry ? .on : .off
        uploadDirectory.stringValue = profile.uploadDirectory
        wakeMAC.stringValue = profile.wakeMAC
        loginID.stringValue = profile.clipboardSession
        let typeIndex = ["x11": 1, "wayland": 2][profile.sessionType ?? ""] ?? 0
        sessionType.selectItem(at: typeIndex)
        service.selectItem(at: profile.kind == .moonlight ? 1 : 0)
        adjustProtocolRows()
    }

    private var atSavedRDPEndpoint: Bool {
        guard let saved = profile.original, saved.kind == .rdp else { return false }
        return saved.host == profile.host && saved.port == profile.port
    }

    private func discardPassword() {
        password.stringValue = ""
        remember.state = .off
    }

    private func displayTrust() {
        let saved = atSavedRDPEndpoint && !profile.certificateSHA256.isEmpty
        trustLabel.stringValue = saved ? "Remembered" : "Checked when you connect"
        trustLabel.toolTip = saved ? profile.certificateSHA256 : nil
        forgetCertificate.isHidden = !saved
    }

    @objc private func forgetTrust() {
        cancelTest()
        lastCheck = nil
        discardPassword()
        profile.certificateSHA256 = ""
        displayTrust()
        status.stringValue = "Save the profile to forget its certificate. Reconnect to trust the replacement."
    }

    private func adjustProtocolRows() {
        let sunshine = service.indexOfSelectedItem == 1
        rdpRows.forEach { $0.isHidden = sunshine }
        sunshineRows.forEach { $0.isHidden = !sunshine }
        serviceHint.stringValue = sunshine
            ? "Sunshine may ask for a pairing PIN when you connect."
            : "Use Windows Remote Desktop or Linux RDP. On GNOME, enter the Login Details and port shown."
        // Keep a legacy login editable so removing its SSH target never leaves an invalid hidden value.
        loginRow.isHidden = !sunshine && loginID.stringValue.isEmpty
        loginLabel.stringValue = sunshine ? "Clipboard login" : "Legacy clipboard login"
        loginID.setAccessibilityLabel(loginLabel.stringValue)
        loginID.toolTip = sunshine ? nil : "RDP no longer uses this login. Clear it if you remove the SSH target."
        clipboardHint.stringValue = sunshine
            ? "SSH is optional for Sunshine. Add a target for two-way text sharing."
            : "RDP uses the native clipboard without SSH. Enable clipboard redirection on the server."
    }

    @objc private func switchProfile() {
        if let id = profiles.selectedItem?.representedObject as? String,
           let tile = store.config.tiles.first(where: { $0.id == id }) {
            profile = WorkspaceProfile(tile: tile)
        } else { profile = WorkspaceProfile() }
        loadFields()
    }

    @objc private func switchProtocol() {
        cancelTest()
        lastCheck = nil
        status.stringValue = ""
        discardPassword()
        adjustProtocolRows()
    }

    private func useCandidate(_ candidate: DiscoveryCandidate, service detected: DiscoveryService) {
        let kind: WorkspaceConfig.Kind = detected == .rdp ? .rdp : .moonlight
        profile = WorkspaceProfile(host: candidate.address, kind: kind)
        profile.label = candidate.name ?? candidate.address
        loadFields()
    }

    func controlTextDidChange(_ notification: Notification) {
        cancelTest()
        lastCheck = nil
        status.stringValue = ""
        if let field = notification.object as? NSTextField, field === host || field === username || field === port {
            if field === username { usernameEdited = true }
            discardPassword()
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard service.indexOfSelectedItem == 0, let field = notification.object as? NSTextField,
              field === host || field === port else { return }
        do { try applyRDPEndpoint() }
        catch { status.stringValue = error.localizedDescription }
    }

    private static func rdpEndpoint(_ input: String) -> (host: String, port: Int?)? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.range(of: #"\A[A-Za-z0-9.:\[\]-]+\z"#, options: .regularExpression) != nil else { return nil }
        // A bare IPv6 address always names a host, even when its last segment looks like a port.
        if let host = DesktopDiscovery.normalizedAddress(text) { return (host, nil) }
        guard let colon = text.lastIndex(of: ":") else { return nil }
        let address = String(text[..<colon])
        guard !address.contains(":") || (address.first == "[" && address.last == "]"),
              let host = DesktopDiscovery.normalizedAddress(address),
              let port = UInt16(text[text.index(after: colon)...]), port > 0 else { return nil }
        return (host, Int(port))
    }

    private func applyRDPEndpoint() throws {
        if profile.original?.kind == .rdp, host.stringValue != profile.host || port.stringValue != String(profile.port) {
            discardPassword()
        }
        guard let endpoint = Self.rdpEndpoint(host.stringValue) else {
            throw SetupInputError(message: "Enter a hostname or IP address, optionally with a port from 1 to 65535. Use [IPv6]:port for IPv6.")
        }
        guard let number = endpoint.port ?? Int(port.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...65535).contains(number) else { throw DiscoveryError.invalidPort }
        // Preserve the original login binding across DNS case changes and equivalent IPv6 spellings.
        if let saved = profile.original, saved.kind == .rdp, saved.port == number, let address = saved.host,
           DesktopDiscovery.normalizedAddress(address)?.lowercased() == endpoint.host.lowercased() {
            host.stringValue = address
        } else {
            host.stringValue = endpoint.host
        }
        port.stringValue = String(number)
        guard profile.host != host.stringValue || profile.port != number else { return }
        let automaticLogin = atSavedRDPEndpoint ? profile.username : ""
        if username.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) != automaticLogin {
            usernameEdited = true
        }
        profile.host = host.stringValue
        profile.port = number
        if !usernameEdited { username.stringValue = atSavedRDPEndpoint ? profile.username : "" }
        displayTrust()
    }

    private func draft() throws -> WorkspaceProfile {
        if service.indexOfSelectedItem == 0 { try applyRDPEndpoint() }
        var value = profile
        func integer(_ field: NSTextField, name: String, range: ClosedRange<Int>) throws -> Int {
            guard let number = Int(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)),
                  range.contains(number) else {
                throw SetupInputError(message: "Enter a \(name) from \(range.lowerBound) to \(range.upperBound).")
            }
            return number
        }
        value.label = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        value.kind = service.indexOfSelectedItem == 1 ? .moonlight : .rdp
        value.autoReconnect = [1: true, 2: false][autoReconnect.indexOfSelectedItem]
        if value.kind == .rdp {
            if !atSavedRDPEndpoint { value.certificateSHA256 = "" }
            value.dynamicResolution = dynamicResolution.state == .off ? false : profile.dynamicResolution.map { _ in true }
            value.username = username.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !password.stringValue.isEmpty && value.username.isEmpty {
                throw SetupInputError(message: "Enter the user name for this password.")
            }
        } else {
            value.host = DesktopDiscovery.normalizedAddress(host.stringValue) ?? host.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            value.app = application.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            value.fps = try integer(fps, name: "frame rate", range: 1...Int(Int32.max))
        }
        if value.label.isEmpty { value.label = value.host }
        value.width = try integer(width, name: "width", range: 1...65_535)
        value.height = try integer(height, name: "height", range: 1...65_535)
        value.sshTarget = ssh.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        value.telemetry = telemetry.state == .on
        value.uploadDirectory = uploadDirectory.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        value.wakeMAC = wakeMAC.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.telemetry && value.sshTarget.isEmpty {
            throw SetupInputError(message: "Enter an SSH target to show host usage.")
        }
        value.clipboardSession = loginID.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        value.sessionType = [1: "x11", 2: "wayland"][sessionType.indexOfSelectedItem]
        return value
    }

    @objc private func save() {
        cancelTest()
        do {
            let value = try draft()
            let config = try store.save(profile: value)
            guard let tile = config.tiles.first(where: { $0.id == value.id }) else {
                throw SetupInputError(message: "The saved profile could not be located. Reopen Settings to reload it.")
            }
            profile = WorkspaceProfile(tile: tile)
            let sameEndpoint = tile.kind == value.kind && tile.host == value.host && tile.port == value.port &&
                tile.username == value.username && (tile.normalizedCertificateSHA256 ?? "") ==
                    value.certificateSHA256.replacingOccurrences(of: ":", with: "").lowercased()
            let enteredPassword = value.kind == .rdp && !password.stringValue.isEmpty
            let secret = enteredPassword && sameEndpoint ? password.stringValue : nil
            var message = enteredPassword && !sameEndpoint
                ? "Profile saved. Connection settings changed on disk. Verify the address and reenter the password."
                : "Profile saved. Connection changes apply on the next connection."
            var pending = secret.map { (password: $0, remember: false) }
            if let secret, let user = tile.username, remember.state == .on {
                if let savePassword {
                    if tile.certificateSHA256 == nil {
                        pending?.remember = true
                        message = "Profile saved. Connect and verify the certificate to save this password in Keychain."
                    } else if savePassword(secret, tile, user) == errSecSuccess {
                        pending = nil
                    } else { message = "Profile saved. Keychain could not save the password. It is available for the next connection only." }
                } else { message = "Profile saved. Keychain saving requires the native build." }
            }
            let check = lastCheck ?? "Connection has not been tested."
            onSave(config, tile, pending)
            loadFields()
            status.stringValue = message + " " + check
        } catch { status.stringValue = error.localizedDescription }
    }

    @objc private func testConnection() {
        cancelTest()
        do {
            let value = try draft()
            _ = try store.preview(profile: value)
            lastCheck = nil
            status.stringValue = "Checking desktop services…"
            task = Task { [weak self] in
                do {
                    let result = try await DesktopDiscovery.test(address: value.host, rdpPort: value.port)
                    try Task.checkCancellation()
                    var messages = [String]()
                    if result.services.count > 1 { messages.append("Both RDP and Sunshine responded. Testing the selected protocol.") }
                    let selected: DiscoveryService = value.kind == .rdp ? .rdp : .sunshine
                    guard result.services.contains(selected) else {
                        let detected = result.services.map(\.label).joined(separator: ", ")
                        throw SetupInputError(message: detected.isEmpty
                            ? "No supported desktop service responded. Check the address, network and port. You can still save this profile."
                            : "\(detected) responded. The selected protocol did not respond.")
                    }
                    if selected == .rdp {
                        if result.rdpSecurityAccepted == true {
                            messages.append("RDP negotiation succeeded. Connect to verify the server certificate and guest sign-in.")
                        } else {
                            messages.append("RDP responded but refused the requested secure connection. Check the server’s TLS or NLA configuration.")
                        }
                    } else {
                        messages.append("Sunshine responded.")
                        #if canImport(CSheprdrMoonlight)
                        if let pairing = try SunshinePairing.load(host: value.host) {
                            try await SunshineClient.test(host: value.host, app: value.app, pairing: pairing)
                            messages.append("Server identity, pairing and published app verified.")
                        } else { messages.append("Choose Pair with Sunshine to verify server identity and pairing.") }
                        #endif
                    }
                    try Task.checkCancellation()
                    let report = messages.joined(separator: " ")
                    self?.lastCheck = report
                    self?.status.stringValue = report
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.lastCheck = error.localizedDescription
                    self?.status.stringValue = error.localizedDescription
                }
            }
        } catch { status.stringValue = error.localizedDescription }
    }

    @objc private func startPairing() {
        cancelTest()
        #if canImport(CSheprdrMoonlight)
        do {
            let value = try draft()
            _ = try store.preview(profile: value)
            if try SunshinePairing.load(host: value.host) != nil {
                status.stringValue = "A pairing is saved for this host. Use Test Connection to verify it."
                return
            }
            let code = String(format: "%04d", Int.random(in: 0...9999))
            status.stringValue = "Enter PIN \(code) in Sunshine on \(value.host)."
            task = Task { [weak self] in
                do {
                    let pairing = try await SunshineClient.pair(host: value.host, pin: code)
                    try Task.checkCancellation()
                    try pairing.save(host: value.host)
                    self?.status.stringValue = "Paired with Sunshine. The identity was saved to Keychain."
                } catch {
                    if !Task.isCancelled { self?.status.stringValue = error.localizedDescription }
                }
            }
        } catch { status.stringValue = error.localizedDescription }
        #else
        status.stringValue = "Pairing requires the native build."
        #endif
    }

    private func cancelTest() {
        task?.cancel()
        task = nil
    }

    func stop() {
        cancelTest()
        discardPassword()
        discovery.cancel()
    }
}

private struct SetupInputError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
