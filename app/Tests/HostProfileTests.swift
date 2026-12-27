import AppKit
import Testing
@testable import SheprdrCompanion

@Test func hostProfileAudioCanFollowFocusOnlyWithAnExplicitWindowSetting() throws {
    let source = WorkspaceSettingsStore.starter
    let defaults = try WorkspaceConfig.load(Data(source.utf8))
    #expect(defaults.window.followFocusAudio == nil)
    for enabled in [false, true] {
        let text = source.replacingOccurrences(of: "[window]", with: "[window]\nfollow_focus_audio = \(enabled)")
        let config = try WorkspaceConfig.load(Data(text.utf8))
        #expect(config.window.followFocusAudio == enabled)
    }
}

@Test func hostProfileRejectsInvalidOrInapplicableHostSettings() throws {
    let starter = WorkspaceSettingsStore.starter
    let fields = ["telemetry = false", "upload_directory = '~/Downloads'", "wake_mac = '02:00:00:00:00:01'"]
    for field in fields {
        #expect(throws: (any Error).self) { try WorkspaceConfig.load(Data((starter + "\n" + field).utf8)) }
    }
    for kind in [WorkspaceConfig.Kind.rdp, .moonlight] {
        let defaults = WorkspaceProfile(host: "host.test", kind: kind).fields
        let guest = starter + "\n[[tiles]]\n" + defaults.map { "\($0.key) = \($0.value)\n" }.joined()
        _ = try WorkspaceConfig.load(Data((guest + fields.joined(separator: "\n")).utf8))
        for bad in ["telemetry = true", "wake_mac = 'ff:ff:ff:ff:ff:ff'", "upload_directory = '~/../unsafe'"] {
            #expect(throws: (any Error).self) { try WorkspaceConfig.load(Data((guest + bad).utf8)) }
        }
    }
}

@Test func hostProfileRoundTripsHostFieldsWithoutInsertingDefaults() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let store = try WorkspaceSettingsStore(url: url)
    for kind in [WorkspaceConfig.Kind.rdp, .moonlight] {
        let fresh = WorkspaceProfile(host: "desktop.test", kind: kind)
        let initial = try #require(try store.save(profile: fresh).tiles.last)
        #expect(initial.telemetry == nil && initial.uploadDirectory == nil && initial.wakeMAC == nil)
        var edit = WorkspaceProfile(tile: initial)
        #expect(!edit.telemetry && edit.uploadDirectory == "~/Downloads" && edit.wakeMAC.isEmpty)
        edit.sshTarget = "user@desktop"
        edit.telemetry = true
        edit.uploadDirectory = "~/Documents"
        edit.wakeMAC = "02:01:02:03:04:05"
        try store.save(profile: edit)
        let read = try #require(try WorkspaceSettingsStore(url: url).config.tiles.last)
        #expect(read.telemetry == true && read.uploadDirectory == edit.uploadDirectory && read.wakeMAC == edit.wakeMAC)
        var clear = WorkspaceProfile(tile: read)
        #expect(clear.telemetry && clear.uploadDirectory == edit.uploadDirectory && clear.wakeMAC == edit.wakeMAC)
        clear.telemetry = false
        clear.sshTarget = ""
        clear.uploadDirectory = ""
        clear.wakeMAC = ""
        let cleared = try #require(try store.save(profile: clear).tiles.last)
        #expect(cleared.telemetry == false && cleared.uploadDirectory == nil && cleared.wakeMAC == nil)
        #expect(WorkspaceProfile(tile: cleared).uploadDirectory == "~/Downloads")
    }
}

@Test func hostProfilePreservesCommentsAndRejectsConcurrentEditsOfTheSameSetting() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let store = try WorkspaceSettingsStore(url: url)
    let initial = try #require(try store.save(profile: WorkspaceProfile(host: "office.test")).tiles.last)
    let source = try String(contentsOf: url, encoding: .utf8)
    let external = source + """
    telemetry = false # leave off
    upload_directory = '~/Downloads' # default
    custom_note = 'untouched'

    """
    try external.write(to: url, atomically: true, encoding: .utf8)
    var rename = WorkspaceProfile(tile: initial)
    rename.label = "Renamed"
    let renamed = try #require(try store.save(profile: rename).tiles.last)
    let expected = external.replacingOccurrences(of: #"label = "office.test""#, with: #"label = "Renamed""#)
    #expect(try String(contentsOf: url, encoding: .utf8) == expected)
    var form = WorkspaceProfile(tile: renamed)
    form.uploadDirectory = "/srv/data"
    let current = expected.replacingOccurrences(of: "'~/Downloads'", with: "'~/NewFolder'")
    try current.write(to: url, atomically: true, encoding: .utf8)
    #expect(throws: WorkspaceEditError.self) { try store.save(profile: form) }
    #expect(try String(contentsOf: url, encoding: .utf8) == current)
}

@Test @MainActor func hostProfileEditorKeepsEachDesktopSeparateAcrossProfileAndProtocolSwitches() throws {
    _ = NSApplication.shared
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let store = try WorkspaceSettingsStore(url: url)
    let first = WorkspaceProfile(host: "desk.test")
    let second = WorkspaceProfile(host: "stream.test", kind: .moonlight)
    try store.save(profile: first)
    try store.save(profile: second)
    var saved: [WorkspaceConfig.Tile] = []
    let editor = WorkspaceSettingsProfileEditor(store: store, address: nil, profileID: first.id) { _, tile, _ in
        saved.append(tile)
    }
    defer { editor.stop() }
    let form = editor.form
    let profiles = try #require(form.setupControl("Profile", as: NSPopUpButton.self))
    let service = try #require(form.setupControl("Protocol", as: NSPopUpButton.self))
    let ssh = try #require(form.setupControl("SSH target", as: NSTextField.self))
    let telemetry = try #require(form.setupViews.first { $0.identifier?.rawValue == "vm.telemetry" } as? NSButton)
    let upload = try #require(form.setupControl("Upload folder", as: NSTextField.self))
    let wake = try #require(form.setupControl("Wake-on-LAN", as: NSTextField.self))
    let save = try #require(form.setupViews.first { $0.identifier?.rawValue == "vm.save" } as? NSButton)
    #expect(telemetry.state == .off && upload.stringValue == "~/Downloads" && wake.stringValue.isEmpty)
    telemetry.state = .on
    upload.stringValue = "  ~/Transfers "
    wake.stringValue = " 02:00:00:00:00:01 "
    save.sendAction(save.action, to: save.target)
    #expect(saved.isEmpty)
    ssh.stringValue = "desk"
    for index in [1, 0] {
        service.selectItem(at: index)
        service.sendAction(service.action, to: service.target)
        #expect(!telemetry.isHiddenOrHasHiddenAncestor && telemetry.state == .on)
        #expect(!upload.isHiddenOrHasHiddenAncestor && !wake.isHiddenOrHasHiddenAncestor)
    }
    save.sendAction(save.action, to: save.target)
    let rdp = try #require(saved.last)
    #expect(rdp.id == first.id && rdp.telemetry == true && rdp.uploadDirectory == "~/Transfers")
    #expect(rdp.wakeMAC == "02:00:00:00:00:01")
    profiles.selectItem(withTitle: second.label)
    profiles.sendAction(profiles.action, to: profiles.target)
    #expect(telemetry.state == .off && upload.stringValue == "~/Downloads" && wake.stringValue.isEmpty)
    ssh.stringValue = "stream"
    telemetry.state = .on
    upload.stringValue = "/srv/drop"
    save.sendAction(save.action, to: save.target)
    let stream = try #require(saved.last)
    #expect(stream.id == second.id && stream.telemetry == true && stream.uploadDirectory == "/srv/drop")
    profiles.selectItem(withTitle: first.label)
    profiles.sendAction(profiles.action, to: profiles.target)
    #expect(telemetry.state == .on && wake.stringValue == rdp.wakeMAC && upload.stringValue == rdp.uploadDirectory)
}
