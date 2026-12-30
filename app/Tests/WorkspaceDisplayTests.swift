#if canImport(CSheprdrRDP)
import AppKit
import Testing
@testable import SheprdrCompanion

extension NativeWorkspaceShellTests {
    @Test(.enabled(if: CGSessionCopyCurrentDictionary() != nil, "Requires a graphical login."))
    func coalescedPresentationReadsOnlyNewVisibleDesktopRevisions() async throws {
        try await withWorkspace(controlledVisibility: true) { window in
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.kind == .rdp })
            let video = try #require(card.video)
            let shell = try #require(window.delegate as? NativeWorkspace)
            #expect(shell.frames == nil)
            for _ in 0..<120 where !video.isVisibleForPresentation { try await Task.sleep(for: .milliseconds(20)) }
            try #require(video.isVisibleForPresentation)
            let session = try attachReady(card, to: window)
            session.status = .connecting
            let deadline = ContinuousClock.now + .seconds(10)
            while shell.frames?.timeInterval != 0.05, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(shell.frames?.timeInterval == 0.05)
            session.status = .ready
            try await Task.sleep(for: .milliseconds(800))
            #expect(session.presentations == 1)
            let count = session.revisionReads
            try await Task.sleep(for: .milliseconds(550))
            let idleReads = session.revisionReads - count
            #expect((1...10).contains(idleReads))
            session.revision = 8
            for _ in 0..<60 where session.presentations < 2 { try await Task.sleep(for: .milliseconds(10)) }
            #expect(session.presentations == 2)
            let fresh = session.revisionReads
            #expect(shell.frames?.timeInterval == 1.0 / 60)
            for _ in 0..<100 where session.revisionReads - fresh < 7 { try await Task.sleep(for: .milliseconds(10)) }
            #expect(session.revisionReads - fresh >= 7)
            window.orderOut(nil)
            session.revision = 9
            try await Task.sleep(for: .milliseconds(600))
            #expect(session.presentations == 2)
            window.orderFrontRegardless()
            for _ in 0..<90 where session.presentations < 3 { try await Task.sleep(for: .milliseconds(15)) }
            #expect(session.presentations == 3)
            let next = try attachReady(card, to: window, generation: 9)
            next.revision = 9
            try await Task.sleep(for: .milliseconds(320))
            #expect(next.presentations == 1)
            card.primary.performClick(nil)
            #expect(shell.frames == nil)
        }
    }

    @Test(.enabled(if: CGSessionCopyCurrentDictionary() != nil, "Requires a graphical login."))
    func enlargedRDPUsesSettledBackingPixelsAndHonorsFixedProfiles() async throws {
        try await withWorkspace(controlledVisibility: true, configure: { file in
            let store = try WorkspaceSettingsStore(url: file)
            for tile in store.config.tiles where tile.kind == .rdp && tile.id != "vm104" {
                var fitted = WorkspaceProfile(tile: tile)
                fitted.dynamicResolution = true
                try store.save(profile: fitted)
            }
        }) { window in
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let dynamic = try attachReady(cards[0], to: window)
            let fixed = try attachReady(cards[1], to: window)
            let video = try #require(cards[0].video)
            let menu = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            @MainActor func pixels() -> CGSize {
                let bounds = video.convertToBacking(video.bounds)
                return CGSize(width: Int(bounds.width.rounded()) & ~1, height: Int(bounds.height.rounded()))
            }
            try await Task.sleep(for: .milliseconds(650))
            #expect(dynamic.resizes.isEmpty && fixed.resizes.isEmpty)
            cards[0].zoomButton.performClick(nil)
            try await Task.sleep(for: .milliseconds(120))
            #expect(dynamic.resizes.isEmpty)
            try await Task.sleep(for: .milliseconds(650))
            #expect(dynamic.resizes == [pixels()])
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Hero + Filmstrip"))
            try await Task.sleep(for: .milliseconds(760))
            #expect(dynamic.resizes.count == 2 && dynamic.resizes.last == pixels())
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Focus Desktop 2"))
            try await Task.sleep(for: .milliseconds(700))
            #expect(cards[0].isThumbnail && dynamic.resizes.count == 2 && fixed.resizes.isEmpty)
            cards[0].popOutButton.performClick(nil)
            let other = try #require(cards[0].window)
            try #require(other !== window)
            defer { other.close() }
            for width in [610, 710, 811] {
                other.setContentSize(.init(width: width, height: 502))
                try await Task.sleep(for: .milliseconds(65))
            }
            try await Task.sleep(for: .milliseconds(820))
            #expect(dynamic.resizes.count == 3 && dynamic.resizes.last == pixels())
        }
    }

    @Test func nativeClipboardFollowsFocusAndSharesOneTileButtonAndPastePath() async throws {
        try await withWorkspace { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView as? WorkspaceContentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let board = shell.pasteboard
            try #require(board.name != NSPasteboard.Name.general)
            board.clearContents()
            board.setString("already copied", forType: .string)
            let peers = try cards.prefix(2).map { card in
                try attachReady(card, to: window)
                let peer = RDPClipboardTests.Peer(card.tile.id)
                shell.attach(peer, profile: card.tile)
                return peer
            }
            cards[0].focusButton.performClick(nil)
            #expect(peers[0].active && !peers[1].active)
            #expect(cards[0].clipboardConnected && cards[0].sendClipboard.isEnabled)
            #expect(cards[0].sendClipboard.toolTip?.contains("RDP") == true)
            try await Task.sleep(for: .milliseconds(300))
            #expect(peers.allSatisfy { $0.offered.isEmpty })
            cards[0].sendClipboard.performClick(nil)
            #expect(peers[0].texts == ["already copied"] && peers[0].manual == [true])
            board.clearContents()
            board.setString("new Mac copy", forType: .string)
            for _ in 0..<60 where peers[0].texts.count < 2 { try await Task.sleep(for: .milliseconds(15)) }
            #expect(peers[0].texts.last == "new Mac copy" && peers[1].texts.isEmpty)
            cards[1].focusButton.performClick(nil)
            try #require(!peers[0].active && peers[1].active)
            peers[1].next = .unicode(try GuestPasteText("guest copy", limit: 128).rdpData)
            for _ in 0..<60 where board.string(forType: .string) != "guest copy" { try await Task.sleep(for: .milliseconds(15)) }
            #expect(board.string(forType: .string) == "guest copy")
            cards[1].primary.performClick(nil)
            #expect(!peers[1].active && !cards[1].clipboardConnected)
            cards[0].focusButton.performClick(nil)
            shell.applicationDidResignActive(Notification(name: NSApplication.didResignActiveNotification))
            #expect(!peers[0].active)
        }
    }

    @Test func clipboardHelpCanRevokeALiveSessionAndReenableSharingWithoutReplayingPrivateCopies() async throws {
        var config: URL?
        try await withWorkspace(configure: { file in
            config = file
            try WorkspaceSettingsStore(url: file).save(clipboardMode: "shared")
        }) { window in
            let file = try #require(config)
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView as? WorkspaceContentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let card = try #require(cards.first)
            try attachReady(card, to: window)
            let peer = RDPClipboardTests.Peer(card.tile.id)
            shell.attach(peer, profile: card.tile)
            card.focusButton.performClick(nil)
            try #require(peer.active && root.focusedGuest?() == peer.target)
            let help = try #require(NSApp.helpMenu)
            let item = try #require(help.item(withTitle: "Clipboard Help"))
            help.performActionForItem(at: help.index(of: item))
            let settings = try #require(NSApp.windows.first { $0.isVisible && $0.title == "Clipboard" })
            defer { settings.close() }
            #expect(root.focusedGuest?() == nil)
            let save = try #require(buttons("Save Clipboard", in: settings).first)
            try #require(buttons("None", in: settings).first).performClick(nil)
            save.performClick(nil)
            #expect(try WorkspaceSettingsStore(url: file).config.clipboard.mode == "none")
            #expect(peer.revoked == 1 && !peer.active && card.sendClipboard.isHidden)
            shell.pasteboard.clearContents()
            shell.pasteboard.setString("private", forType: .string)
            try #require(buttons("Mac → Guest", in: settings).first).performClick(nil)
            save.performClick(nil)
            #expect(try WorkspaceSettingsStore(url: file).config.clipboard.mode == "mac_to_guest")
            try await Task.sleep(for: .milliseconds(300))
            #expect(peer.offered.isEmpty && !peer.active && !card.sendClipboard.isHidden)
            shell.pasteboard.clearContents()
            shell.pasteboard.setString("fresh", forType: .string)
            for _ in 0..<80 where peer.offered.isEmpty { try await Task.sleep(for: .milliseconds(15)) }
            #expect(peer.texts == ["fresh"] && !peer.active)
        }
    }

    @Test func editPasteReadsOnlyTheInjectedWorkspacePasteboard() async throws {
        try await withWorkspace { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView as? WorkspaceContentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let board = shell.pasteboard
            try #require(board.name != NSPasteboard.Name.general)
            let peers = try cards.prefix(2).map { card in
                try attachReady(card, to: window)
                let peer = RDPClipboardTests.Peer(card.tile.id)
                shell.attach(peer, profile: card.tile)
                return peer
            }
            cards[1].focusButton.performClick(nil)
            board.clearContents()
            board.setString("private fixture", forType: .string)
            root.paste(nil)
            for _ in 0..<60 where peers[1].pasted.isEmpty { try await Task.sleep(for: .milliseconds(15)) }
            if case let .text(value) = peers[1].pasted.first {
                #expect(value.text == "private fixture")
            } else { Issue.record("Expected text from the private pasteboard") }
            peers[1].pasted.removeAll()
            let image = try #require(cards[1].video?.nativeScreenshot())
            let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            board.clearContents()
            board.setData(png, forType: .png)
            root.paste(nil)
            for _ in 0..<60 where peers[1].pasted.isEmpty { try await Task.sleep(for: .milliseconds(15)) }
            if case .image = peers[1].pasted.first {} else { Issue.record("RDP image paste missing") }
            #expect(peers[0].pasted.isEmpty)
        }
    }

    @Test func sunshineClipboardRunsOnlyForLiveDesktopsAndLeavesRDPAvailable() async throws {
        let env = "SHEPRDR_CLIPHUB_MAC"
        let old = ProcessInfo.processInfo.environment[env]
        defer {
            if let old { setenv(env, old, 1) }
            else { unsetenv(env) }
        }
        var marker: URL?
        try await withWorkspace(configure: { file in
            let helper = file.deletingLastPathComponent().appendingPathComponent("clip-fixture")
            marker = helper.appendingPathExtension("pid")
            try "#!/bin/sh\necho $$ >> \"$0.pid\"\nexec /bin/cat\n"
                .write(to: helper, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
            try #require(setenv(env, helper.path, 1) == 0)
            try #require(ProcessInfo.processInfo.environment[env] == helper.path)
            let store = try WorkspaceSettingsStore(url: file)
            var remote = WorkspaceProfile(tile: try #require(store.config.tiles.first { $0.kind == .moonlight }))
            remote.sshTarget = "guest-fixture.invalid"
            try store.save(profile: remote)
        }) { window in
            let log = try #require(marker)
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let rdp = cards[0]
            let sunshine = cards[2]
            try attachReady(rdp, to: window)
            shell.attach(RDPClipboardTests.Peer(rdp.tile.id), profile: rdp.tile)
            rdp.focusButton.performClick(nil)
            try await Task.sleep(for: .milliseconds(350))
            #expect(!FileManager.default.fileExists(atPath: log.path))
            try #require(rdp.clipboardConnected)
            let desktop = try attachReady(sunshine, to: window)
            desktop.status = .connecting
            try await Task.sleep(for: .milliseconds(180))
            #expect(!FileManager.default.fileExists(atPath: log.path))
            desktop.status = .ready
            for _ in 0..<90 where !FileManager.default.fileExists(atPath: log.path) { try await Task.sleep(for: .milliseconds(20)) }
            let pids = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").compactMap { Int32($0) }
            try #require(pids.count == 1)
            let pid = pids[0]
            #expect(kill(pid, 0) == 0 && rdp.clipboardConnected)
            sunshine.primary.performClick(nil)
            for _ in 0..<80 where kill(pid, 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
            #expect(kill(pid, 0) == -1 && errno == ESRCH)
            #expect(rdp.clipboardConnected && rdp.sendClipboard.isEnabled)
        }
    }

    @Test(arguments: ["sent", "send_failed"])
    func sunshinePasteWaitsForTheGuestClipboardBeforePressingKeys(result: String) async throws {
        let env = "SHEPRDR_CLIPHUB_MAC"
        let old = ProcessInfo.processInfo.environment[env]
        defer {
            if let old { setenv(env, old, 1) }
            else { unsetenv(env) }
        }
        var reply: URL?
        try await withWorkspace(configure: { file in
            let helper = file.deletingLastPathComponent().appendingPathComponent("paste-fixture")
            reply = helper.appendingPathExtension("reply")
            let store = try WorkspaceSettingsStore(url: file)
            var remote = WorkspaceProfile(tile: try #require(store.config.tiles.first { $0.kind == .moonlight }))
            remote.sshTarget = "guest-fixture.invalid"
            try store.save(profile: remote)
            try """
            #!/bin/sh
            echo '{"target":"\(remote.id)","state":"connected"}'
            while IFS= read -r line; do
                case "$line" in *send_at*) ;; *) continue ;; esac
                revision=$(printf '%s' "$line" | /usr/bin/sed 's/.*"revision":\\([0-9]*\\).*/\\1/')
                while [ ! -e "$0.reply" ]; do /bin/sleep 0.02; done
                echo "{\\"target\\":\\"\(remote.id)\\",\\"state\\":\\"\(result)\\",\\"revision\\":$revision}"
            done
            """.write(to: helper, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
            try #require(setenv(env, helper.path, 1) == 0)
        }) { window in
            let release = try #require(reply)
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView as? WorkspaceContentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let card = try #require(cards.first { $0.tile.kind == .moonlight })
            let desktop = try attachReady(card, to: window, transport: .moonlight)
            card.focusButton.performClick(nil)
            shell.pasteboard.clearContents()
            shell.pasteboard.setString("private fixture", forType: .string)
            root.paste(nil)
            for _ in 0..<150 where !card.clipboardConnected { try await Task.sleep(for: .milliseconds(20)) }
            try #require(card.clipboardConnected)
            for _ in 0..<20 where desktop.typed.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
            try #require(desktop.typed == ["private fixture"], "Without the helper, Sunshine types the text.")

            desktop.keys.removeAll()
            root.paste(nil)
            try await Task.sleep(for: .milliseconds(300))
            #expect(desktop.keys.isEmpty, "The guest clipboard still holds older text.")
            try Data().write(to: release)
            let pasted = ["56:down", "114:down", "114:up", "56:up"]
            if result == "sent" {
                for _ in 0..<100 where desktop.keys.count < 4 { try await Task.sleep(for: .milliseconds(20)) }
                #expect(desktop.keys == pasted)
            } else {
                try await Task.sleep(for: .milliseconds(300))
                #expect(desktop.keys.isEmpty)
            }
            #expect(desktop.typed.count == 1)

            card.sendClipboard.performClick(nil)
            let expected = result == "sent" ? "Copied to \(card.tile.label)" : GuestPasteError.notDelivered.rawValue
            @MainActor func shown() -> Bool { card.status.stringValue == expected || card.pasteError.stringValue == expected }
            for _ in 0..<100 where !shown() { try await Task.sleep(for: .milliseconds(20)) }
            #expect(shown())
        }
    }

    @Test func desktopActivitySamplesDamageOncePerSecondAndResetsOnReplacement() async throws {
        try await withWorkspace { window in
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.kind == .rdp })
            let session = try attachReady(card, to: window)
            let now = TimeInterval(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
            session.damageTimestamp = now - 135
            try await Task.sleep(for: .milliseconds(700))
            #expect(session.observations == 1)
            #expect(card.activity == "Idle 2m" && card.status.stringValue.contains("Idle 2m"))
            session.damageTimestamp = now
            for _ in 0..<65 where card.activity != "Active" { try await Task.sleep(for: .milliseconds(20)) }
            #expect(card.activity == "Active" && session.observations == 2)
            let next = try attachReady(card, to: window, generation: 2)
            next.damageTimestamp = now - 200
            try await Task.sleep(for: .milliseconds(250))
            #expect(card.activity == "Idle 3m" && next.observations == 1)
            card.primary.performClick(nil)
            #expect(card.activity.isEmpty)
        }
    }

    @Test(arguments: ["remove", "target", "login", "display", "address"])
    func enablingClipboardNeverRestartsAnEditedSunshineDestination(_ field: String) async throws {
        let env = "SHEPRDR_CLIPHUB_MAC"
        let old = ProcessInfo.processInfo.environment[env]
        defer {
            if let old { setenv(env, old, 1) } else { unsetenv(env) }
        }
        var url: URL?
        try await withWorkspace(configure: { file in
            url = file
            let helper = file.deletingLastPathComponent().appendingPathComponent("relay-fixture")
            try "#!/bin/sh\nprintf '%s\\n' \"$@\" >> \"$0.calls\"\nexec /bin/cat\n"
                .write(to: helper, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
            try #require(setenv(env, helper.path, 1) == 0)
            let store = try WorkspaceSettingsStore(url: file)
            try store.save(clipboardMode: "none")
            var remote = WorkspaceProfile(tile: try #require(store.config.tiles.first { $0.kind == .moonlight }))
            remote.sshTarget = "original.invalid"
            try store.save(profile: remote)
        }) { window in
            let file = try #require(url)
            let log = file.deletingLastPathComponent().appendingPathComponent("relay-fixture.calls")
            let card = try #require(window.contentView?.setupViews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.kind == .moonlight })
            let live = try attachReady(card, to: window, transport: .moonlight)
            let store = try WorkspaceSettingsStore(url: file)
            var remote = WorkspaceProfile(tile: card.tile)
            switch field {
            case "remove": remote.sshTarget = ""
            case "target": remote.sshTarget = "replacement.invalid"
            case "login": remote.clipboardSession = "c2"
            case "display": remote.sessionType = "x11"
            default: remote.host = "new.invalid"
            }
            let changed = try store.save(profile: remote)
            let help = try #require(NSApp.helpMenu)
            help.performActionForItem(at: help.indexOfItem(withTitle: "Clipboard Help"))
            let settings = try #require(NSApp.windows.first { $0.isVisible && $0.title == "Clipboard" })
            defer { settings.close() }
            try #require(buttons("Mac → Guest", in: settings).first).performClick(nil)
            try #require(buttons("Save Clipboard", in: settings).first).performClick(nil)
            try #require(card.oneWayClipboard && !live.disconnected && changed.tiles.contains(card.tile))
            try await Task.sleep(for: .milliseconds(250))
            #expect(!FileManager.default.fileExists(atPath: log.path))
        }
    }

    @Test func editedRDPDestinationCannotReceiveSharedCopiesOrCaptureInputUntilReconnect() async throws {
        var url: URL?
        try await withWorkspace(configure: { file in
            url = file
            try WorkspaceSettingsStore(url: file).save(clipboardMode: "shared")
        }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView as? WorkspaceContentView)
            let card = try #require(root.setupViews.compactMap { $0 as? NativeTileCard }.first { $0.tile.kind == .rdp })
            try attachReady(card, to: window)
            let peer = RDPClipboardTests.Peer(card.tile.id)
            shell.attach(peer, profile: card.tile)
            var now = ProcessInfo.processInfo.systemUptime + 5
            shell.uptime = { now }
            shell.frames?.fire()
            try #require(peer.active)
            var profile = WorkspaceProfile(tile: card.tile)
            profile.host = "other.invalid"
            try WorkspaceSettingsStore(url: #require(url)).save(profile: profile)
            let view = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            view.performActionForItem(at: view.indexOfItem(withTitle: "Use ⌘1–9 to Focus Desktops"))
            try #require(card.tile.host == profile.host)
            card.focusButton.performClick(nil)
            #expect(root.focusedGuest?() == nil && !card.selected)
            #expect(card.status.stringValue.contains("Reconnect"))
            shell.pasteboard.clearContents()
            shell.pasteboard.setString("for new desktop", forType: .string)
            root.paste(nil)
            now += 1
            shell.frames?.fire()
            try await Task.sleep(for: .milliseconds(100))
            #expect(!peer.active && peer.offered.isEmpty && peer.pasted.isEmpty)

            let replacement = RDPClipboardTests.Peer(card.tile.id, 2)
            shell.attach(replacement, profile: card.tile)
            card.focusButton.performClick(nil)
            #expect(root.focusedGuest?() == replacement.target && replacement.active)
        }
    }
}
#endif
