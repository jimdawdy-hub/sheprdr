#if canImport(CSheprdrRDP)
import AppKit
import Testing
@testable import SheprdrCompanion

@MainActor
private struct HostActionFixture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store: WorkspaceSettingsStore
    var executable: URL { directory.appendingPathComponent("operation") }
    var record: String {
        (try? String(contentsOf: executable.appendingPathExtension("record"), encoding: .utf8)) ?? ""
    }
    var operations: HostOperations {
        let wake = directory.appendingPathComponent("wake")
        return HostOperations(ssh: executable, sftp: executable, terminal: executable, sendWake: { try $0.write(to: wake) })
    }

    init(_ script: String) throws {
        _ = NSApplication.shared
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        store = try WorkspaceSettingsStore(url: directory.appendingPathComponent("config.toml"))
        try Data(("#!/bin/sh\n" + script + "\n").utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }

    func wait(for condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(condition())
    }

    func window(for card: NativeTileCard) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.contentView = card
        return window
    }

    func sheetText(in window: NSWindow) throws -> String {
        let content = try #require(window.attachedSheet?.contentView)
        func text(in view: NSView) -> [String] {
            if let field = view as? NSTextField { return [field.stringValue] }
            return view.subviews.flatMap { text(in: $0) }
        }
        return text(in: content).joined(separator: " ")
    }
}

@Test @MainActor func tileHostActionsPollOnlyVisibleOptedInSessionsEveryTenSeconds() async throws {
    let fixture = try HostActionFixture("""
    echo poll >> "$0.record"
    /bin/cat <<'SAMPLE'
    cpu  100 0 20 800 5 3 2 0
    cpu  120 0 26 860 15 5 4 0
    MemTotal: 8388608 kB
    MemAvailable: 3145728 kB
    44, 61, 1536, 16384
    SAMPLE
    """)
    defer { fixture.remove() }
    var settings = WorkspaceProfile(host: "127.0.0.1")
    settings.sshTarget = "guest@synthetic"
    let card = try NativeTileCard(tile: fixture.store.preview(profile: settings))
    let actions = TileHostActions(card: card, operations: fixture.operations)
    defer { actions.stop() }
    let target = DesktopInputTarget(id: card.tile.id, generation: 1, transport: .rdp)
    actions.update(profile: card.tile, target: target, visible: true, now: 0)
    settings.telemetry = true
    let profile = try fixture.store.preview(profile: settings)
    actions.update(profile: profile, target: nil, visible: true, now: 1)
    actions.update(profile: profile, target: target, visible: false, now: 2)
    try await Task.sleep(for: .milliseconds(100))
    #expect(fixture.record.isEmpty)
    for _ in 0..<4 { actions.update(profile: profile, target: target, visible: true, now: 3) }
    let labels = card.subviews.compactMap { $0 as? NSTextField }
    try await fixture.wait { labels.contains { $0.stringValue.contains("CPU 30%") } }
    let badge = try #require(labels.first { $0.stringValue.contains("CPU 30%") })
    #expect(badge.stringValue.contains("RAM 63%") && badge.stringValue.contains("GPU 44%"))
    let details = try #require(badge.toolTip)
    #expect(details.contains("RAM 5120 / 8192 MiB"))
    #expect(details.contains("GPU 44%") && details.contains("61 °C"))
    #expect(details.contains("VRAM 1536 / 16384 MiB"))
    actions.update(profile: profile, target: target, visible: true, now: 12.99)
    try await Task.sleep(for: .milliseconds(100))
    #expect(fixture.record == "poll\n")
    actions.update(profile: profile, target: target, visible: true, now: 13)
    try await fixture.wait { fixture.record == "poll\npoll\n" }
    actions.update(profile: profile, target: target, visible: false, now: 13.1)
    #expect(badge.stringValue.isEmpty && badge.toolTip == nil)
    actions.update(profile: profile, target: target, visible: false, now: 100)
    actions.update(profile: profile, target: target, visible: true, now: 101)
    try await fixture.wait { badge.stringValue.contains("CPU 30%") }
    #expect(fixture.record == "poll\npoll\npoll\n")
    actions.stop()
    #expect(badge.stringValue.isEmpty && badge.toolTip == nil)
}

@Test @MainActor func tileHostActionsCancelHiddenTelemetryAndRecoverAfterFailure() async throws {
    let fixture = try HostActionFixture(#"""
    if [ ! -e "$0.record" ]; then
        echo "$$" > "$0.record"
        exec /bin/sleep 20
    fi
    if [ ! -e "$0.ready" ]; then
        echo 'private synthetic process output'
        exit 1
    fi
    /bin/cat <<'SAMPLE'
    cpu 1 2 3 4 5 6 7 8
    cpu 1 2 3 5 5 6 7 8
    MemTotal: 2048 kB
    MemAvailable: 1024 kB
    SAMPLE
    """#)
    defer { fixture.remove() }
    var settings = WorkspaceProfile(host: "desktop.invalid")
    settings.sshTarget = "guest@synthetic"
    settings.telemetry = true
    let card = try NativeTileCard(tile: fixture.store.preview(profile: settings))
    let actions = TileHostActions(card: card, operations: fixture.operations)
    defer { actions.stop() }
    let target = DesktopInputTarget(id: card.tile.id, generation: 1, transport: .rdp)
    actions.update(profile: card.tile, target: target, visible: true, now: 0)
    try await fixture.wait { !fixture.record.isEmpty }
    let pid = try #require(Int32(fixture.record.trimmingCharacters(in: .whitespacesAndNewlines)))
    try #require(pid > 1 && kill(pid, 0) == 0)
    actions.update(profile: card.tile, target: target, visible: false, now: 1)
    try await fixture.wait { kill(pid, 0) == -1 && errno == ESRCH }
    actions.update(profile: card.tile, target: target, visible: true, now: 2)
    let labels = card.subviews.compactMap { $0 as? NSTextField }
    try await fixture.wait { labels.contains { $0.stringValue == "Stats unavailable" } }
    let badge = try #require(labels.first { $0.stringValue == "Stats unavailable" })
    #expect(badge.toolTip == HostOperationError.commandFailed.localizedDescription)
    try Data().write(to: fixture.executable.appendingPathExtension("ready"))
    actions.update(profile: card.tile, target: target, visible: true, now: 12)
    try await fixture.wait { badge.stringValue == "CPU 0% · RAM 50%" }
    #expect(badge.toolTip?.contains("GPU") == false)
    actions.update(profile: card.tile, target: nil, visible: true, now: 13)
    #expect(badge.stringValue.isEmpty && badge.toolTip == nil)
}

extension NativeWorkspaceShellTests {
    @Test(arguments: [true, false])
    func tileHostActionsConfirmTheExactOfflineServiceAndInvalidateStaleChoices(rdp: Bool) async throws {
        let fixture = try HostActionFixture(#"printf '%s\n' "$@" >> "$0.record""#)
        defer { fixture.remove() }
        var settings = WorkspaceProfile(host: "desktop.invalid", kind: rdp ? .rdp : .moonlight)
        settings.sshTarget = "guest@synthetic"
        settings.wakeMAC = "02:00:00:00:00:01"
        let card = try NativeTileCard(tile: fixture.store.preview(profile: settings))
        let owner = fixture.window(for: card)
        defer { owner.orderOut(nil) }
        let actions = TileHostActions(card: card, operations: fixture.operations)
        defer { actions.stop() }
        let menu = NSMenu()
        actions.append(to: menu)
        #expect(menu.items.map(\.title) == ["Open SSH in Terminal", "Restart Remote Desktop Service…", "Wake-on-LAN"])
        let restart = menu.indexOfItem(withTitle: "Restart Remote Desktop Service…")
        try #require(restart >= 0)
        menu.performActionForItem(at: restart)
        let text = try fixture.sheetText(in: owner)
        #expect(text.contains("guest@synthetic") && text.contains("desktop.invalid"))
        #expect(text.lowercased().contains(rdp ? "xrdp" : "sunshine"))
        if rdp { #expect(text.contains("Windows") && text.contains("GNOME")) }
        let sheet = try #require(owner.attachedSheet)
        let cancel = try #require(buttons("Cancel", in: sheet).first)
        #expect(buttons("Restart", in: sheet).first?.hasDestructiveAction == true)
        cancel.performClick(nil)
        try await fixture.wait { owner.attachedSheet == nil }
        #expect(fixture.record.isEmpty)

        menu.performActionForItem(at: restart)
        try #require(owner.attachedSheet != nil)
        settings.sshTarget = "guest@other"
        let changed = try fixture.store.preview(profile: settings)
        actions.update(profile: changed, target: nil, visible: false, now: 1)
        try await fixture.wait { owner.attachedSheet == nil }
        menu.performActionForItem(at: restart)
        #expect(owner.attachedSheet == nil && fixture.record.isEmpty)
        let beforeWakeEdit = NSMenu()
        actions.append(to: beforeWakeEdit)
        let staleWake = try #require(beforeWakeEdit.item(withTitle: "Wake-on-LAN"))
        settings.wakeMAC = "02:00:00:00:00:02"
        actions.update(profile: try fixture.store.preview(profile: settings), target: nil, visible: false, now: 2)
        #expect(!actions.validateMenuItem(staleWake))
        let current = NSMenu()
        actions.append(to: current)
        current.performActionForItem(at: restart)
        let confirmation = try #require(owner.attachedSheet)
        try #require(buttons("Restart", in: confirmation).first).performClick(nil)
        try await fixture.wait { !fixture.record.isEmpty }
        let command = rdp ? "sudo -n systemctl restart xrdp" : "systemctl --user restart sunshine"
        #expect(fixture.record.hasSuffix("\nguest@other\n\(command)\n"))
    }

    @Test func tileHostActionsRequireAnActiveDestinationAndExplicitUploadConsent() async throws {
        let fixture = try HostActionFixture(#"""
        for item in "$@"; do destination="$item"; done
        folder=$(/usr/bin/sed -n '1s/^@cd //p' "$3")
        echo "$destination:$folder/" >> "$0.record"
        /bin/sleep 0.3
        """#)
        defer { fixture.remove() }
        var settings = WorkspaceProfile(host: "desktop.invalid", kind: .moonlight)
        let card = try NativeTileCard(tile: fixture.store.preview(profile: settings))
        let owner = fixture.window(for: card)
        defer { owner.orderOut(nil) }
        var edits = 0
        card.onEditProfile = { edits += 1 }
        let actions = TileHostActions(card: card, operations: fixture.operations)
        defer { actions.stop() }
        let target = DesktopInputTarget(id: card.tile.id, generation: 1, transport: .moonlight)
        let second = fixture.directory.appendingPathComponent("local file.txt")
        try Data("synthetic".utf8).write(to: second)
        let files = [fixture.executable, second]
        let drop = try #require(card.onFiles)
        drop(files)
        #expect(owner.attachedSheet == nil)
        actions.update(profile: card.tile, target: target, visible: true, now: 0)
        drop(files)
        card.layoutSubtreeIfNeeded()
        let pill = try #require(card.subviews.compactMap { $0 as? NSButton }.first {
            !$0.isHidden && $0.title.contains("SSH")
        })
        pill.performClick(nil)
        #expect(edits == 1 && fixture.record.isEmpty)

        settings.sshTarget = "guest@synthetic"
        actions.update(profile: try fixture.store.preview(profile: settings), target: target, visible: true, now: 0.5)
        let other = fixture.directory.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        let duplicate = other.appendingPathComponent("LOCAL FILE.txt")
        try Data("different".utf8).write(to: duplicate)
        drop([second, duplicate])
        try await fixture.wait { owner.attachedSheet != nil || pill.title.lowercased().contains("rename") }
        try #require(owner.attachedSheet == nil && fixture.record.isEmpty)
        #expect(pill.title.lowercased().contains("capitalization"))

        drop(files)
        // Change destinations before the first preflight can present its prompt.
        settings.uploadDirectory = "/srv/inbox"
        let destination = try fixture.store.preview(profile: settings)
        actions.update(profile: destination, target: target, visible: true, now: 1)
        drop(files)
        try await fixture.wait { owner.attachedSheet != nil }
        let text = try fixture.sheetText(in: owner)
        #expect(text.contains("2 files") && text.contains("guest@synthetic") && text.contains("/srv/inbox"))
        #expect(text.lowercased().contains("existing") && text.lowercased().contains("replace"))
        #expect(text.lowercased().contains("interrupt") && text.lowercased().contains("partial file"))
        #expect(text.contains("hidden") && text.contains("completed"))
        let sheet = try #require(owner.attachedSheet)
        drop(files)
        #expect(owner.attachedSheet === sheet && fixture.record.isEmpty)
        try #require(buttons("Cancel", in: sheet).first).performClick(nil)
        try await fixture.wait { owner.attachedSheet == nil }
        #expect(fixture.record.isEmpty)
        drop(files)
        try await fixture.wait { owner.attachedSheet != nil }
        let confirmed = try #require(owner.attachedSheet)
        try #require(buttons("Upload", in: confirmed).first).performClick(nil)
        try await fixture.wait { pill.title.contains("1 of 2") }
        settings.telemetry = true
        actions.update(profile: try fixture.store.preview(profile: settings), target: target, visible: false, now: 2)
        try #require(pill.title.contains("1 of 2"))
        drop(files)
        #expect(owner.attachedSheet == nil)
        try await fixture.wait { pill.title == "Uploaded 2 files" }
        #expect(fixture.record == String(repeating: "guest@synthetic:/srv/inbox/\n", count: 2))

        drop(files)
        try await fixture.wait { owner.attachedSheet != nil }
        let last = try #require(owner.attachedSheet)
        try #require(buttons("Upload", in: last).first).performClick(nil)
        try await fixture.wait { fixture.record.split(separator: "\n").count == 3 }
        actions.update(profile: destination, target: nil, visible: false, now: 4)
        try await Task.sleep(for: .milliseconds(500))
        #expect(fixture.record.split(separator: "\n").count == 3 && pill.title.isEmpty)
        actions.stop()
        #expect(card.onFiles == nil)
    }

    @Test func tileHostActionsRejectReplacementsDuringUploadConfirmation() async throws {
        let fixture = try HostActionFixture(#"echo attempted >> "$0.record""#)
        defer { fixture.remove() }
        var settings = WorkspaceProfile(host: "desktop.invalid")
        settings.sshTarget = "guest@synthetic"
        let card = try NativeTileCard(tile: fixture.store.preview(profile: settings))
        let owner = fixture.window(for: card)
        defer { owner.orderOut(nil) }
        let actions = TileHostActions(card: card, operations: fixture.operations)
        defer { actions.stop() }
        let target = DesktopInputTarget(id: card.tile.id, generation: 1, transport: .rdp)
        actions.update(profile: card.tile, target: target, visible: true, now: 0)
        let file = fixture.directory.appendingPathComponent("selected")
        try Data("original".utf8).write(to: file)
        card.onFiles?([fixture.executable, file])
        try await fixture.wait { owner.attachedSheet != nil }
        let sheet = try #require(owner.attachedSheet)
        try Data("replacement".utf8).write(to: file, options: .atomic)
        try #require(buttons("Upload", in: sheet).first).performClick(nil)
        let error = HostOperationError.invalidFiles.localizedDescription
        try await fixture.wait { !fixture.record.isEmpty || !buttons(error, in: owner).isEmpty }
        #expect(fixture.record.isEmpty)
        #expect(!buttons(error, in: owner).isEmpty)
    }

    @Test func workspaceHostActionsReflectOnlyTheConfiguredProfileAndLinkAnUnconfiguredDrop() async throws {
        let fixture = try HostActionFixture("exit 1")
        defer { fixture.remove() }
        try await withWorkspace(configure: { file in
            let store = try WorkspaceSettingsStore(url: file)
            var profile = WorkspaceProfile(tile: try #require(store.config.tiles.first { $0.kind == .rdp }))
            profile.sshTarget = "guest@synthetic"
            profile.wakeMAC = "02:00:00:00:00:01"
            try store.save(profile: profile)
        }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let configured = try #require(cards.first { $0.tile.sshTarget != nil })
            let other = try #require(cards.first { $0.tile.kind == .moonlight })
            let offline = try #require(configured.makeMenu?())
            let plain = try #require(other.makeMenu?())
            for title in ["Open SSH in Terminal", "Restart Remote Desktop Service…", "Wake-on-LAN"] {
                #expect(offline.item(withTitle: title) != nil)
                #expect(plain.item(withTitle: title) == nil)
            }
            try attachReady(other, to: window, transport: .moonlight)
            shell.frames?.fire()
            other.onFiles?([fixture.executable])
            other.layoutSubtreeIfNeeded()
            let hint = try #require(buttons("Add an SSH target to send files", in: window).first)
            #expect(hint.isEnabled && !hint.isHidden)
            hint.performClick(nil)
            let editor = try #require(NSApp.windows.first { $0.isVisible && $0.title == "VM Setup" })
            defer { editor.close() }
            let address = try #require(editor.contentView?.setupViews.first { $0.identifier?.rawValue == "vm.address" } as? NSTextField)
            #expect(address.stringValue == other.tile.host)
        }
    }

    @Test(arguments: ["disconnect", "failed", "replace", "hide", "quit"])
    func workspaceHostUploadsStopWithTheirConnectionAndOnQuit(_ reason: String) async throws {
        let fixture = try HostActionFixture(#"""
        if [ "$1" = "-T" ]; then exit 0; fi
        trap '' TERM
        for item in "$@"; do destination="$item"; done
        folder=$(/usr/bin/sed -n '1s/^@cd //p' "$3")
        printf '%s %s\n' "$$" "$destination:$folder/" >> "$0.record"
        exec /bin/sleep 20
        """#)
        let operations = fixture.operations
        defer { operations.stop(); fixture.remove() }
        var pid: pid_t = 0
        var held: NativeTileCard?
        try await withWorkspace(configure: { file in
            let store = try WorkspaceSettingsStore(url: file)
            var profile = WorkspaceProfile(tile: try #require(store.config.tiles.first { $0.kind == .rdp }))
            profile.sshTarget = "guest@synthetic"
            profile.uploadDirectory = "/srv/drop"
            try store.save(profile: profile)
        }, prepare: { $0.hostOperations = operations }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.sshTarget != nil })
            held = card
            let session = try attachReady(card, to: window)
            shell.frames?.fire()
            card.onFiles?([fixture.executable])
            try await fixture.wait { window.attachedSheet != nil }
            let sheet = try #require(window.attachedSheet)
            try #require(buttons("Upload", in: sheet).first).performClick(nil)
            try await fixture.wait { fixture.record.contains("guest@synthetic:/srv/drop/") }
            pid = try #require(fixture.record.split(separator: " ").first.flatMap { pid_t($0) })
            try #require(pid > 1 && kill(pid, 0) == 0)
            card.onRename?("Renamed during upload")
            try #require(card.tile.label == "Renamed during upload")
            #expect(!buttons("Uploading 0 of 1", in: window).isEmpty)
            switch reason {
            case "disconnect": card.primary.performClick(nil)
            case "failed": session.status = .failed("Disconnected"); shell.frames?.fire()
            case "replace": try attachReady(card, to: window, generation: 2)
            case "hide": card.removeButton.performClick(nil)
            default: return
            }
            for _ in 0..<60 where kill(pid, 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
            #expect(kill(pid, 0) == -1 && errno == ESRCH)
            #expect(buttons("Uploading 0 of 1", in: window).isEmpty)
            if reason == "hide" { #expect(card.onFiles == nil) }
        }
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
        #expect(held?.onFiles == nil)
        await #expect(throws: CancellationError.self) {
            try await operations.restart(.xrdp, target: "guest@synthetic")
        }
    }

    @Test(.enabled(if: CGSessionCopyCurrentDictionary() != nil, "Requires a graphical login."))
    func workspaceHostSettingsUpdateTheLiveDesktopAndPauseUsageWhileHidden() async throws {
        let fixture = try HostActionFixture("""
        echo poll >> "$0.record"
        echo "cpu 100 0 20 800 5 3 2 0"
        echo "cpu 120 0 26 860 15 5 4 0"
        echo "MemTotal: 8388608 kB"
        echo "MemAvailable: 3145728 kB"
        """)
        defer { fixture.remove() }
        var now = 1000.0
        try await withWorkspace(prepare: { shell in
            shell.hostOperations = fixture.operations
            shell.uptime = { now }
        }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let card = cards[0]
            let peer = try attachReady(card, to: window)
            shell.frames?.fire()
            let menu = try #require(card.makeMenu?())
            #expect(menu.item(withTitle: "Open SSH in Terminal") == nil)
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Edit Profile"))
            let editor = try #require(NSApp.windows.first { $0.isVisible && $0.title == "VM Setup" })
            defer { editor.close() }
            let form = try #require(editor.contentView)
            let target = try #require(form.setupControl("SSH target", as: NSTextField.self))
            let telemetry = try #require(form.setupViews.first { $0.identifier?.rawValue == "vm.telemetry" } as? NSButton)
            let save = try #require(form.setupViews.first { $0.identifier?.rawValue == "vm.save" } as? NSButton)
            target.stringValue = "guest@new"
            telemetry.state = .on
            save.performClick(nil)
            editor.orderOut(nil)
            window.level = .floating
            window.orderFrontRegardless()
            try await fixture.wait { card.video?.isVisibleForPresentation == true }
            shell.frames?.fire()
            #expect(card.tile.sshTarget == "guest@new" && !peer.disconnected)
            #expect(card.makeMenu?().item(withTitle: "Open SSH in Terminal") != nil)
            let fields = card.subviews.compactMap { $0 as? NSTextField }
            for _ in 0..<100 where fixture.record.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            #expect(fixture.record == "poll\n")
            for _ in 0..<80 where !fields.contains(where: { $0.stringValue.contains("CPU 30%") }) {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(fields.contains { $0.stringValue.contains("CPU 30%") })
            cards[1].zoomButton.performClick(nil)
            now += 20
            shell.frames?.fire()
            try await Task.sleep(for: .milliseconds(150))
            #expect(fixture.record == "poll\n")
            #expect(!fields.contains { $0.stringValue.contains("CPU 30%") })
            telemetry.state = .off
            target.stringValue = ""
            save.performClick(nil)
            cards[1].zoomButton.performClick(nil)
            shell.frames?.fire()
            #expect(card.makeMenu?().item(withTitle: "Open SSH in Terminal") == nil && !peer.disconnected)
            try await Task.sleep(for: .milliseconds(150))
            #expect(fixture.record == "poll\n")
        }
    }

    @Test(arguments: ["Address", "RDP port", "User name", "Protocol"])
    func workspaceHostChangesCannotRetargetAnOldDesktopOrLeaveActionableStaleMenus(_ field: String) async throws {
        let fixture = try HostActionFixture("echo poll >> \"$0.record\"")
        defer { fixture.remove() }
        try await withWorkspace(configure: { file in
            let store = try WorkspaceSettingsStore(url: file)
            var profile = WorkspaceProfile(tile: try #require(store.config.tiles.first { $0.kind == .rdp }))
            profile.sshTarget = "guest@original"
            try store.save(profile: profile)
        }, prepare: { $0.hostOperations = fixture.operations }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.sshTarget != nil })
            let original = try attachReady(card, to: window)
            shell.frames?.fire()
            let old = try #require(card.makeMenu?())
            let restart = "Restart Remote Desktop Service…"
            let action = try #require(old.item(withTitle: restart))
            let edit = old.indexOfItem(withTitle: "Edit Profile")
            old.performActionForItem(at: edit)
            let editor = try #require(NSApp.windows.first { $0.isVisible && $0.title == "VM Setup" })
            defer { editor.close() }
            let form = try #require(editor.contentView)
            let ssh = try #require(form.setupControl("SSH target", as: NSTextField.self))
            let save = try #require(form.setupViews.first { $0.identifier?.rawValue == "vm.save" } as? NSButton)
            let before = card.tile
            if field == "Protocol" {
                let picker = try #require(form.setupControl(field, as: NSPopUpButton.self))
                picker.selectItem(at: 1)
                picker.sendAction(picker.action, to: picker.target)
            } else {
                let input = try #require(form.setupControl(field, as: NSTextField.self))
                input.stringValue = field == "RDP port" ? "3391" : "different.invalid"
            }
            ssh.stringValue = "guest@different"
            save.performClick(nil)
            try #require(!before.hasSameRDPLogin(as: card.tile) && !original.disconnected)
            let stale = action.target as? TileHostActions
            #expect(stale?.validateMenuItem(action) != true)
            shell.frames?.fire()
            #expect(card.onFiles == nil)
            #expect(card.makeMenu?().item(withTitle: restart) == nil)
            card.primary.performClick(nil)
            #expect(original.disconnected)
            let offline = try #require(card.makeMenu?())
            let newAction = try #require(offline.item(withTitle: restart))
            offline.performActionForItem(at: offline.index(of: newAction))
            let first = try #require(window.attachedSheet)
            #expect(try fixture.sheetText(in: window).contains("guest@different"))
            window.endSheet(first, returnCode: .cancel)
            try await fixture.wait { window.attachedSheet == nil }
            ssh.stringValue = ""
            save.performClick(nil)
            #expect(card.tile.sshTarget == nil)
            #expect(card.makeMenu?().item(withTitle: restart) == nil)
            #expect(fixture.record.isEmpty)
        }
    }

    @Test func workspaceHostActionsReturnIfAnEditedSunshineConnectionFailsDuringPreparation() async throws {
        try await withWorkspace { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.kind == .moonlight })
            let (stream, done) = AsyncStream<Void>.makeStream()
            defer { done.finish() }
            shell.startMoonlight(card) {
                for await _ in stream {}
                throw SunshineControlError.changedIdentity
            }
            let menu = try #require(card.makeMenu?())
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Edit Profile"))
            let editor = try #require(NSApp.windows.first { $0.isVisible && $0.title == "VM Setup" })
            defer { editor.close() }
            let form = try #require(editor.contentView)
            let address = try #require(form.setupControl("Address", as: NSTextField.self))
            let ssh = try #require(form.setupControl("SSH target", as: NSTextField.self))
            let save = try #require(form.setupViews.first { $0.identifier?.rawValue == "vm.save" } as? NSButton)
            address.stringValue = "different.invalid"
            ssh.stringValue = "guest@next"
            save.performClick(nil)
            try #require(card.tile.host == "different.invalid" && card.primary.title == "Cancel")
            #expect(card.makeMenu?().item(withTitle: "Open SSH in Terminal") == nil)
            done.finish()
            for _ in 0..<100 where card.primary.title == "Cancel" { try await Task.sleep(for: .milliseconds(10)) }
            #expect(card.primary.title == "Reconnect")
            #expect(card.makeMenu?().item(withTitle: "Open SSH in Terminal") != nil)
        }
    }
}
#endif
