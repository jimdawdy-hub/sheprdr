import AppKit
import Foundation
import Testing
@testable import SheprdrCompanion

struct WorkspaceSettingsTests {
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
    @Test @MainActor func clipboardTabAppliesAllThreeModesAndPersistsOnlyTheMode() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let source = WorkspaceSettingsStore.starter.replacingOccurrences(of: "max_bytes = 1048576", with: "max_bytes = 321 # keep")
        try source.write(to: url, atomically: true, encoding: .utf8)
        let store = try WorkspaceSettingsStore(url: url)
        var saves = 0
        let settings = WorkspaceSettingsController(store: store) { _ in saves += 1 }
        settings.showKeybindings()
        defer { settings.window.close() }
        let tabs = try #require(settings.window.contentView?.findSettingsView("settings.tabs", type: NSSegmentedControl.self))
        #expect((0..<tabs.segmentCount).map { tabs.label(forSegment: $0) } == ["VM Setup", "Keybindings", "Clipboard"])
        tabs.selectedSegment = 2
        _ = tabs.sendAction(tabs.action, to: tabs.target)
        let root = try #require(settings.window.contentView)
        let shared = try #require(root.findSettingsView("clipboard.shared", type: NSButton.self))
        #expect(shared.state == .on)
        for mode in ["mac_to_guest", "none", "shared"] {
            let choice = try #require(root.findSettingsView("clipboard.\(mode)", type: NSButton.self))
            choice.performClick(nil)
            #expect(choice.state == .on)
            #expect(try String(contentsOf: url, encoding: .utf8) == source.replacingOccurrences(of: "mode = \"shared\"", with: "mode = \"\(mode)\""))
        }
        #expect(saves == 3)
    }

    @Test @MainActor func anOfflineProfileSavedInSetupReloadsWithoutItsPassword() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = directory.appendingPathComponent("config.toml")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try WorkspaceSettingsStore(url: url)
        var saves = 0
        let settings = WorkspaceSettingsController(store: store) { _ in saves += 1 }
        settings.showVMSetup(address: "manual.example")
        defer { settings.window.close() }
        let root = try #require(settings.window.contentView)
        let user = try #require(root.findSettingsView("vm.username", type: NSTextField.self))
        let password = try #require(root.findSettingsView("vm.password", type: NSSecureTextField.self))
        user.stringValue = "testuser"
        password.stringValue = "test-only-local-marker"
        let button = try #require(root.findSettingsView("vm.save", type: NSButton.self))
        button.performClick(nil)
        #expect(saves == 1)
        let saved = try #require(WorkspaceSettingsStore(url: url).config.tiles.first { $0.kind == .rdp })
        #expect(saved.host == "manual.example")
        #expect(saved.username == "testuser")
        #expect(try !String(contentsOf: url, encoding: .utf8).contains("test-only-local-marker"))
        #expect(settings.takeRDPCredentials(for: saved)?.password == "test-only-local-marker")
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
