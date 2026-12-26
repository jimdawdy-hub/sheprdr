import AppKit
import Testing
@testable import SheprdrCompanion

@MainActor
struct WorkspaceSettingsClipboardTests {
    @Test func setupControlsStayReachableAtMinimumWindowSize() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try WorkspaceSettingsStore(url: url)
        let settings = WorkspaceSettingsController(store: store) { _ in }
        settings.showVMSetup(address: "desktop.example")
        let window = settings.window
        defer { window.close() }
        window.setFrame(NSRect(origin: window.frame.origin, size: window.minSize), display: true)
        let root = try #require(window.contentView)
        let service = try #require(root.setupControl("Protocol", as: NSPopUpButton.self))
        #expect(root.setupControl("Legacy clipboard login", as: NSTextField.self) == nil)
        #expect(root.setupControl("Clipboard login", as: NSTextField.self) == nil)
        #expect(root.setupControl("Display system", as: NSPopUpButton.self) == nil)
        let scroll = try #require(service.enclosingScrollView)
        let document = try #require(scroll.documentView)
        for index in [0, 1] {
            service.selectItem(at: index)
            service.sendAction(service.action, to: service.target)
            root.layoutSubtreeIfNeeded()
            #expect(window.frame.size == window.minSize)
            #expect(service.frame.width >= service.intrinsicContentSize.width)
            #expect(scroll.hasVerticalScroller && document.frame.height > scroll.contentSize.height)
            let controls = document.setupViews.compactMap { $0 as? NSControl }.filter {
                $0 is NSButton || ($0 as? NSTextField)?.isEditable == true
            }
            #expect(controls.contains { $0.identifier?.rawValue == "vm.save" })
            for control in controls {
                control.scrollToVisible(control.bounds)
                let label = control.accessibilityLabel() ?? control.identifier?.rawValue ?? "Control"
                #expect(!control.visibleRect.isEmpty, "\(label) is unreachable")
                #expect(control.visibleRect.width >= control.bounds.width - 1, "\(label) is clipped")
                if let button = control as? NSButton, !(control is NSPopUpButton) {
                    #expect(button.frame.width >= button.intrinsicContentSize.width, "\(button.title) is truncated")
                }
            }
        }
    }

    @Test func clipboardFieldsFollowProtocolAndPreserveLegacyValues() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try WorkspaceSettingsStore(url: url)
        var profile = WorkspaceProfile(host: "desktop.example")
        profile.sshTarget = "guest-ssh"
        profile.clipboardSession = "c12"
        profile.sessionType = "x11"
        try store.save(profile: profile)
        let settings = WorkspaceSettingsController(store: store) { _ in }
        settings.showVMSetup(profileID: profile.id)
        defer { settings.window.close() }
        let root = try #require(settings.window.contentView)
        let service = try #require(root.setupControl("Protocol", as: NSPopUpButton.self))
        #expect(root.setupControl("SSH target", as: NSTextField.self)?.stringValue == "guest-ssh")
        let legacy = root.setupControl("Legacy clipboard login", as: NSTextField.self)
        #expect(legacy?.stringValue == "c12")
        #expect(legacy?.toolTip?.contains("SSH") == true)
        #expect(root.setupControl("Clipboard login", as: NSTextField.self) == nil)
        #expect(root.setupControl("Display system", as: NSPopUpButton.self) == nil)
        #expect(root.setupLabels.contains { $0.contains("RDP") && $0.contains("native") && $0.contains("redirection") })

        service.selectItem(at: 1)
        service.sendAction(service.action, to: service.target)
        #expect(root.setupControl("SSH target", as: NSTextField.self)?.stringValue == "guest-ssh")
        #expect(root.setupControl("Clipboard login", as: NSTextField.self)?.stringValue == "c12")
        #expect(root.setupControl("Legacy clipboard login", as: NSTextField.self) == nil)
        #expect(root.setupControl("Display system", as: NSPopUpButton.self)?.title == "X11")
        #expect(root.setupLabels.contains { $0.contains("SSH") && $0.contains("optional") && $0.contains("two-way text") })

        service.selectItem(at: 0)
        service.sendAction(service.action, to: service.target)
        #expect(root.setupControl("Clipboard login", as: NSTextField.self) == nil)
        #expect(root.setupControl("Display system", as: NSPopUpButton.self) == nil)
        let name = try #require(root.setupControl("Display name", as: NSTextField.self))
        name.stringValue = "Renamed"
        let save = try #require(root.setupViews.first { $0.identifier?.rawValue == "vm.save" } as? NSButton)
        save.performClick(nil)
        let saved = try #require(try WorkspaceSettingsStore(url: url).config.tiles.first { $0.id == profile.id })
        #expect(saved.label == "Renamed")
        #expect(saved.clipboardSession == "c12" && saved.sessionType == "x11" && saved.sshTarget == "guest-ssh")

        let target = try #require(root.setupControl("SSH target", as: NSTextField.self))
        let login = try #require(root.setupControl("Legacy clipboard login", as: NSTextField.self))
        target.stringValue = ""
        login.stringValue = ""
        save.performClick(nil)
        let cleared = try #require(try WorkspaceSettingsStore(url: url).config.tiles.first { $0.id == profile.id })
        #expect(cleared.clipboardSession == nil && cleared.sshTarget == nil && cleared.sessionType == "x11")
        #expect(root.setupControl("Legacy clipboard login", as: NSTextField.self) == nil)
        #expect(root.setupControl("Clipboard login", as: NSTextField.self) == nil)
    }
}

extension NSView {
    var setupViews: [NSView] { isHidden ? [] : [self] + subviews.flatMap(\.setupViews) }

    var setupLabels: [String] {
        setupViews.compactMap { ($0 as? NSTextField)?.stringValue }
    }

    func setupControl<T: NSControl>(_ label: String, as type: T.Type) -> T? {
        setupViews.compactMap { $0 as? T }.first { $0.accessibilityLabel() == label }
    }
}
