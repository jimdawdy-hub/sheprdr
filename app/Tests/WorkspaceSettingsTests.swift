import AppKit
import Foundation
import Testing
@testable import SheprdrCompanion

struct WorkspaceSettingsTests {
    @Test @MainActor func returningToTheOriginalRDPEndpointRestoresOnlyUntouchedIdentity() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try WorkspaceSettingsStore(url: url)
        var profile = WorkspaceProfile(host: "Desk.example")
        profile.username = "alice"
        profile.certificateSHA256 = String(repeating: "ab", count: 32)
        try store.save(profile: profile)
        let settings = WorkspaceSettingsController(store: store) { _ in }
        settings.showVMSetup(profileID: profile.id)
        defer { settings.window.close() }
        let root = try #require(settings.window.contentView)
        let address = try #require(root.setupControl("Address", as: NSTextField.self))
        let user = try #require(root.setupControl("User name", as: NSTextField.self))
        let password = try #require(root.findSettingsView("vm.password", type: NSSecureTextField.self))
        let forget = try #require(root.findSettingsView("vm.forgetCertificate", type: NSButton.self))
        let save = try #require(root.findSettingsView("vm.save", type: NSButton.self))
        func editAddress(_ value: String) {
            address.stringValue = value
            address.delegate?.controlTextDidEndEditing?(Notification(name: NSControl.textDidEndEditingNotification, object: address))
        }
        password.stringValue = "discard"
        editAddress("desk.example:3390")
        #expect(user.stringValue.isEmpty && password.stringValue.isEmpty && forget.isHidden)
        editAddress("desk.example:3389")
        #expect(user.stringValue == "alice" && !forget.isHidden)
        save.performClick(nil)
        let restored = try #require(store.config.tiles.last)
        #expect(restored.host == "Desk.example" && restored.port == 3389)
        #expect(restored.username == "alice" && restored.certificateSHA256 == profile.certificateSHA256)
        #expect(settings.takeRDPCredentials(for: restored) == nil)

        password.stringValue = "discard"
        editAddress("DESK.example")
        #expect(password.stringValue.isEmpty && user.stringValue == "alice" && !forget.isHidden)
        user.stringValue = "bob"
        user.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: user))
        editAddress("different.example")
        editAddress("desk.example")
        #expect(user.stringValue == "bob" && !forget.isHidden)
        password.stringValue = "discard"
        forget.performClick(nil)
        #expect(password.stringValue.isEmpty)
        user.stringValue = ""
        user.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: user))
        editAddress("different.example")
        editAddress("desk.example")
        #expect(user.stringValue.isEmpty && forget.isHidden)
        save.performClick(nil)
        let forgotten = try #require(store.config.tiles.last)
        #expect(forgotten.host == "Desk.example" && forgotten.username == nil && forgotten.certificateSHA256 == nil)
    }

    @Test @MainActor func pastingANewEndpointDropsThePreviousLoginAndCertificate() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try WorkspaceSettingsStore(url: url)
        var profile = WorkspaceProfile(host: "2001:0db8::4")
        profile.username = "previous"
        profile.certificateSHA256 = String(repeating: "ab", count: 32)
        try store.save(profile: profile)
        let settings = WorkspaceSettingsController(store: store) { _ in }
        settings.showVMSetup(profileID: profile.id)
        defer { settings.window.close() }
        let root = try #require(settings.window.contentView)
        let address = try #require(root.setupControl("Address", as: NSTextField.self))
        let password = try #require(root.findSettingsView("vm.password", type: NSSecureTextField.self))
        let save = try #require(root.findSettingsView("vm.save", type: NSButton.self))
        address.stringValue = "[2001:db8::4]:3389"
        save.performClick(nil)
        let unchanged = try #require(store.config.tiles.last)
        #expect(unchanged.host == profile.host)
        #expect(unchanged.username == profile.username && unchanged.certificateSHA256 == profile.certificateSHA256)
        password.stringValue = "synthetic-marker"
        address.stringValue = "[2001:db8::4]:3390"
        save.performClick(nil)
        let moved = try #require(store.config.tiles.last)
        #expect(moved.port == 3390 && moved.username == nil && moved.certificateSHA256 == nil)
        #expect(settings.takeRDPCredentials(for: moved) == nil)
        let user = try #require(root.setupControl("User name", as: NSTextField.self))
        let port = try #require(root.setupControl("RDP port", as: NSTextField.self))
        address.stringValue = "[2001:db8::9]:3391"
        address.delegate?.controlTextDidEndEditing?(Notification(name: NSControl.textDidEndEditingNotification, object: address))
        #expect(address.stringValue == "2001:db8::9" && port.stringValue == "3391")
        user.stringValue = "replacement"
        password.stringValue = "new-marker"
        save.performClick(nil)
        let replacement = try #require(store.config.tiles.last)
        #expect(replacement.username == "replacement" && replacement.port == 3391)
        #expect(settings.takeRDPCredentials(for: replacement)?.password == "new-marker")
    }

    @Test @MainActor func quickAddAndAddressSplitOnlyUnambiguousRDPPorts() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try WorkspaceSettingsStore(url: url)
        let settings = WorkspaceSettingsController(store: store) { _ in }
        settings.showVMSetup(address: "desk.example:3390")
        defer { settings.window.close() }
        let root = try #require(settings.window.contentView)
        let address = try #require(root.setupControl("Address", as: NSTextField.self))
        let port = try #require(root.setupControl("RDP port", as: NSTextField.self))
        let save = try #require(root.findSettingsView("vm.save", type: NSButton.self))
        #expect(address.stringValue == "desk.example" && port.stringValue == "3390")
        save.performClick(nil)
        #expect(store.config.tiles.last?.host == "desk.example" && store.config.tiles.last?.port == 3390)
        address.stringValue = "[2001:db8::8]:4400"
        save.performClick(nil)
        #expect(address.stringValue == "2001:db8::8" && port.stringValue == "4400")
        address.stringValue = "2001:db8::3389"
        save.performClick(nil)
        let saved = try #require(try WorkspaceSettingsStore(url: url).config.tiles.last)
        #expect(saved.host == "2001:db8::3389" && saved.port == 4400)
        let bytes = try Data(contentsOf: url)
        for invalid in ["rdp://desk:3389", "user@desk:3389", "desk/path:3389", "desk:0", "desk:65536",
                        "desk:+3390", "[::1]:", "[::1]:3390/path", "desk: 3390"] {
            address.stringValue = invalid
            save.performClick(nil)
            #expect(try Data(contentsOf: url) == bytes, "Accepted \(invalid)")
        }
    }

    @Test @MainActor func oneRDPSetupAcceptsWindowsAndLinuxLoginsAndCustomPorts() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try WorkspaceSettingsStore(url: url)
        let settings = WorkspaceSettingsController(store: store) { _ in }
        settings.showVMSetup(address: "guest.example")
        defer { settings.window.close() }
        let root = try #require(settings.window.contentView)
        let service = try #require(root.setupControl("Protocol", as: NSPopUpButton.self))
        let port = try #require(root.setupControl("RDP port", as: NSTextField.self))
        let user = try #require(root.setupControl("User name", as: NSTextField.self))
        let save = try #require(root.findSettingsView("vm.save", type: NSButton.self))
        #expect(service.itemTitles.count == 2 && service.itemTitles.last == "Sunshine")
        #expect(["RDP", "Windows", "GNOME", "xrdp"].allSatisfy { service.title.contains($0) })
        #expect(root.setupLabels.contains { $0.contains("Windows Remote Desktop") && $0.contains("Linux RDP") })
        #expect(root.setupLabels.contains { $0.contains("GNOME") && $0.contains("Login Details") && $0.contains("port") })
        #expect(port.stringValue == "3389" && port.toolTip?.contains("GNOME Remote Desktop") == true)
        #expect(user.placeholderString?.contains(#"DOMAIN\user"#) == true)
        #expect(user.placeholderString?.contains("user@domain") == true)
        for (login, number) in [(#"EXAMPLE\user"#, 3389), ("user@example.test", 3389), ("gnome", 3390)] {
            user.stringValue = login
            port.stringValue = String(number)
            save.performClick(nil)
            let saved = try #require(try WorkspaceSettingsStore(url: url).config.tiles.last)
            #expect(saved.kind == .rdp && saved.username == login && saved.port == number)
        }
        service.selectItem(at: 1)
        service.sendAction(service.action, to: service.target)
        #expect(root.setupLabels.contains { $0.contains("Sunshine") && $0.contains("PIN") })
        #expect(!root.setupLabels.contains { $0.contains("GNOME") })
        #expect(user.isHiddenOrHasHiddenAncestor && port.isHiddenOrHasHiddenAncestor)
    }

    @Test @MainActor func setupPersistsFixedResolutionAndPerDesktopRetryOverrides() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try WorkspaceSettingsStore(url: url)
        let settings = WorkspaceSettingsController(store: store) { _ in }
        settings.showVMSetup(address: "desktop.example")
        defer { settings.window.close() }
        let root = try #require(settings.window.contentView)
        let auto = try #require(root.findSettingsView("vm.autoReconnect", type: NSPopUpButton.self))
        let adapt = try #require(root.findSettingsView("vm.dynamicResolution", type: NSButton.self))
        let save = try #require(root.findSettingsView("vm.save", type: NSButton.self))
        #expect(adapt.state == .on && auto.indexOfSelectedItem == 0)
        #expect(auto.itemTitles == ["Use workspace setting", "On", "Off"])
        adapt.state = .off
        auto.selectItem(at: 2)
        save.performClick(nil)
        let saved = try #require(try WorkspaceSettingsStore(url: url).config.tiles.last)
        #expect(saved.dynamicResolution == false && saved.autoReconnect == false)
        settings.showVMSetup(profileID: saved.id)
        let page = try #require(settings.window.contentView)
        let reconnect = try #require(page.findSettingsView("vm.autoReconnect", type: NSPopUpButton.self))
        let dynamic = try #require(page.findSettingsView("vm.dynamicResolution", type: NSButton.self))
        #expect(dynamic.state == .off && reconnect.indexOfSelectedItem == 2)
        reconnect.selectItem(at: 1)
        dynamic.state = .on
        let update = try #require(page.findSettingsView("vm.save", type: NSButton.self))
        update.performClick(nil)
        #expect(store.config.tiles.last?.autoReconnect == true && store.config.tiles.last?.dynamicResolution != false)
        reconnect.selectItem(at: 0)
        update.performClick(nil)
        #expect(store.config.tiles.last?.autoReconnect == nil)
        let sun = WorkspaceProfile(host: "sun.test", kind: .moonlight)
        try store.save(profile: sun)
        settings.showVMSetup(profileID: sun.id)
        let sunshine = try #require(settings.window.contentView)
        let excluded = try #require(sunshine.findSettingsView("vm.dynamicResolution", type: NSButton.self))
        #expect(excluded.isHiddenOrHasHiddenAncestor)
    }

    @Test @MainActor func forgettingAnRDPCertificateRequiresSavingTheProfile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try WorkspaceSettingsStore(url: url)
        var profile = WorkspaceProfile(host: "guest.example")
        profile.certificateSHA256 = String(repeating: "ab", count: 32)
        _ = try store.save(profile: profile)
        let settings = WorkspaceSettingsController(store: store) { _ in }
        settings.showVMSetup(profileID: profile.id)
        defer { settings.window.close() }
        let root = try #require(settings.window.contentView)
        let forget = try #require(root.findSettingsView("vm.forgetCertificate", type: NSButton.self))
        forget.performClick(nil)
        #expect(store.config.tiles.last?.certificateSHA256 == profile.certificateSHA256)
        let save = try #require(root.findSettingsView("vm.save", type: NSButton.self))
        save.performClick(nil)
        #expect(try WorkspaceSettingsStore(url: url).config.tiles.last?.certificateSHA256 == nil)
    }
    private func tile(_ hostname: String = "rdp.test") throws -> WorkspaceConfig.Tile {
        let json = ["id": "target", "kind": "rdp", "host": hostname, "port": 3389, "label": "Guest", "username": "user"] as [String: Any]
        return try JSONDecoder().decode(WorkspaceConfig.Tile.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test func transientPasswordCanBeConsumedOnceForItsOriginalEndpoint() throws {
        var credentials = PendingRDPLogins()
        let original = try tile()
        credentials.remember("local-test-value", for: original)
        #expect(credentials.take(for: original)?.password == "local-test-value")
        #expect(credentials.take(for: original) == nil)

        credentials.remember("local-test-value", for: original)
        #expect(credentials.take(for: try tile("changed.test")) == nil)
        #expect(credentials.take(for: original) == nil)
    }
}

extension WorkspaceSettingsTests {
    @Test(arguments: [true, false])
    @MainActor func anOfflineProfileSavedInSetupReloadsWithoutItsPassword(remember: Bool) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = directory.appendingPathComponent("config.toml")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try WorkspaceSettingsStore(url: url)
        var saves = 0
        let settings = WorkspaceSettingsController(store: store) { _ in saves += 1 }
        settings.savePassword = { _, _, _ in
            Issue.record("VM Setup wrote a password before a certificate was approved")
            return 0
        }
        settings.showVMSetup(address: "manual.example")
        defer { settings.window.close() }
        let root = try #require(settings.window.contentView)
        let user = try #require(root.findSettingsView("vm.username", type: NSTextField.self))
        let password = try #require(root.findSettingsView("vm.password", type: NSSecureTextField.self))
        user.stringValue = "testuser"
        password.stringValue = "test-only-local-marker"
        let checkbox = try #require(root.setupViews.compactMap { $0 as? NSButton }
            .first { $0.title == "Save password in Keychain" })
        checkbox.state = remember ? .on : .off
        let button = try #require(root.findSettingsView("vm.save", type: NSButton.self))
        button.performClick(nil)
        #expect(saves == 1)
        let saved = try #require(WorkspaceSettingsStore(url: url).config.tiles.first { $0.kind == .rdp })
        #expect(saved.host == "manual.example")
        #expect(saved.username == "testuser")
        #expect(try !String(contentsOf: url, encoding: .utf8).contains("test-only-local-marker"))
        let deferred = root.setupViews.compactMap { $0 as? NSTextField }
            .contains { $0.stringValue.contains("verify the certificate to save") }
        #expect(deferred == remember)
        let pending = try #require(settings.takeRDPCredentials(for: saved))
        #expect(pending.password == "test-only-local-marker")
        #expect(pending.remember == remember)
        #expect(settings.takeRDPCredentials(for: saved) == nil)
    }

    @Test @MainActor func aConcurrentAddressEditCannotReceiveTheDraftPassword() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = directory.appendingPathComponent("config.toml")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try WorkspaceSettingsStore(url: url)
        var profile = WorkspaceProfile(host: "original.example")
        profile.username = "testuser"
        _ = try store.save(profile: profile)
        let settings = WorkspaceSettingsController(store: store) { _ in }
        settings.showVMSetup(profileID: profile.id)
        defer { settings.window.close() }
        let root = try #require(settings.window.contentView)
        let password = try #require(root.findSettingsView("vm.password", type: NSSecureTextField.self))
        password.stringValue = "test-only-local-marker"
        let source = try String(contentsOf: url, encoding: .utf8)
        try source.replacingOccurrences(of: "host = \"original.example\"", with: "host = \"other.example\"")
            .write(to: url, atomically: true, encoding: .utf8)
        let save = try #require(root.findSettingsView("vm.save", type: NSButton.self))
        save.performClick(nil)
        let changed = try #require(store.config.tiles.first { $0.id == profile.id })
        #expect(changed.host == "other.example")
        #expect(settings.takeRDPCredentials(for: changed) == nil)
    }

    @Test @MainActor func manualAndKeybindingEditorsKeepIndependentFields() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try WorkspaceSettingsStore(url: url)
        let settings = WorkspaceSettingsController(store: store) { _ in }
        settings.showVMSetup(address: "desktop.example")
        defer { settings.window.close() }
        #expect(settings.window.title == "VM Setup")
        #expect(settings.window.contentView?.findSettingsView("vm.address", type: NSTextField.self)?.stringValue == "desktop.example")
        settings.showKeybindings()
        #expect(settings.window.title == "Keybindings")
        let root = try #require(settings.window.contentView)
        let zoom = try #require(root.findSettingsView("keys.zoom", type: NSTextField.self))
        let toMac = try #require(root.findSettingsView("keys.mac", type: NSTextField.self))
        let save = try #require(root.findSettingsView("keys.save", type: NSButton.self))
        #expect(zoom.stringValue == store.config.window.zoomHotkey.displayString)
        zoom.stringValue = toMac.stringValue
        save.performClick(nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        zoom.stringValue = "ctrl+opt+8"
        save.performClick(nil)
        #expect(try WorkspaceSettingsStore(url: url).config.window.zoomHotkey.key == "8")
    }
}

private extension NSView {
    func findSettingsView<T: NSView>(_ id: String, type: T.Type) -> T? {
        if identifier?.rawValue == id { return self as? T }
        return subviews.compactMap { $0.findSettingsView(id, type: type) }.first
    }
}
