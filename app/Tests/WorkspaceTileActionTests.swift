#if canImport(CSheprdrRDP)
import AppKit
import Testing
@testable import SheprdrCompanion

extension NativeWorkspaceShellTests {
    private func perform(_ title: String, on card: NativeTileCard) throws {
        let menu = try #require(card.makeMenu?())
        let item = try #require(menu.item(withTitle: title))
        menu.performActionForItem(at: menu.index(of: item))
    }

    @Test func splitComparisonKeepsThePinnedPairInPlaceAndReleasesHiddenFocus() async throws {
        try await withWorkspace { window in
            let root = try #require(window.contentView as? WorkspaceContentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            for card in cards { try attachReady(card, to: window) }
            let menu = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            cards[0].focusButton.performClick(nil)
            try perform("Pin for Split", on: cards[2])
            try perform("Pin for Split", on: cards[1])
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "2-Up Split"))
            root.layoutSubtreeIfNeeded()
            grid.layoutSubtreeIfNeeded()
            #expect(cards[0].window == nil && root.focusedGuest?() == nil)
            #expect(cards[2].frame.minX == 0 && cards[1].frame.minX > 0)
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Overview / Zoom"))
            #expect(cards[2].window === window && cards[0].window == nil && cards[1].window == nil)
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Overview / Zoom"))
            cards[1].focusButton.performClick(nil)
            grid.layoutSubtreeIfNeeded()
            #expect(cards[2].frame.minX == 0 && cards[1].frame.minX > 0)
            #expect(root.focusedGuest?()?.id == cards[1].tile.id)
            try perform("Unpin from Split", on: cards[1])
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Focus Desktop 1"))
            #expect(cards[2].window === window && cards[0].window === window && cards[1].window == nil)
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Grid"))
            try perform("Pin for Split", on: cards[1])
            try perform("Pin for Split", on: cards[0])
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "2-Up Split"))
            #expect(cards[2].window == nil && cards[1].window === window && cards[0].window === window)
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Focus Desktop 3"))
            #expect(cards[2].window === window && root.focusedGuest?()?.id == cards[2].tile.id)
        }
    }

    @Test func detachedSplitPinLeavesTheSurvivingPaneInPlaceOnClickAndKeyboardJump() async throws {
        try await withWorkspace(configure: { file in
            let store = try WorkspaceSettingsStore(url: file)
            try store.save(profile: WorkspaceProfile(host: "127.0.0.4"))
        }) { window in
            let root = try #require(window.contentView as? WorkspaceContentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let sidebar = try #require(root.subviews.compactMap { $0 as? WorkspaceSidebar }.first)
            let menu = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            try #require(cards.count == 4)
            let sessions = try cards.map { try attachReady($0, to: window) }
            for _ in 0..<100 where sidebar.states.count < 4 { try await Task.sleep(for: .milliseconds(20)) }
            try #require(cards.allSatisfy { sidebar.states[$0.tile.id] == "Connected" })
            try perform("Pin for Split", on: cards[0])
            try perform("Pin for Split", on: cards[1])
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "2-Up Split"))
            cards[0].popOutButton.performClick(nil)
            let detached = try #require(cards[0].window)
            try #require(detached !== window)
            defer { detached.close() }
            root.layoutSubtreeIfNeeded()
            grid.layoutSubtreeIfNeeded()
            let left = cards[1].frame
            let right = cards[2].frame
            try #require(cards[1].window === window && cards[2].window === window)
            try #require(left.minX == 0 && right.minX > 0)

            let click = GuestPointerEvent.button(.left, down: true, at: GuestPixel(x: 2, y: 2))
            cards[2].video?.onPointer?(click)
            grid.layoutSubtreeIfNeeded()
            #expect(root.focusedGuest?() == sessions[2].target)
            #expect(sessions[2].pointers == [click])
            #expect(cards[1].window === window && cards[1].frame == left)
            #expect(cards[2].frame == right)
            #expect(cards[1].makeMenu?().item(withTitle: "Unpin from Split") != nil)
            #expect(cards[2].makeMenu?().item(withTitle: "Pin for Split") != nil)

            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Focus Desktop 4"))
            grid.layoutSubtreeIfNeeded()
            #expect(root.focusedGuest?() == sessions[3].target)
            #expect(cards[0].window === detached && cards[2].window == nil)
            #expect(cards[1].window === window && cards[1].frame == left)
            #expect(cards[3].window === window && cards[3].frame == right)
            #expect(cards[1].makeMenu?().item(withTitle: "Unpin from Split") != nil)
        }
    }

    @Test func tileMenuDisconnectsEditsAndRemovesOnlyItsOwnDesktop() async throws {
        try await withWorkspace { window in
            let content = try #require(window.contentView)
            let grid = try #require(content.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let first = try attachReady(cards[0], to: window)
            let second = try attachReady(cards[1], to: window)
            try perform("Disconnect", on: cards[1])
            #expect(!first.disconnected && second.disconnected)
            #expect(cards[1].primary.title == "Connect")
            try perform("Edit Profile", on: cards[1])
            let editor = try #require(NSApp.windows.first { $0.isVisible && $0.title == "VM Setup" })
            defer { editor.close() }
            @MainActor func selectedProfile(_ root: NSView) -> String? {
                if let picker = root as? NSPopUpButton, let id = picker.selectedItem?.representedObject as? String { return id }
                return root.subviews.compactMap(selectedProfile).first
            }
            let form = try #require(editor.contentView)
            #expect(selectedProfile(form) == cards[1].tile.id)
            editor.orderOut(nil)
            try perform("Remove", on: cards[0])
            #expect(first.disconnected && cards[0].window == nil)
            #expect(cards[1].window === window && cards[2].window === window)
        }
    }

    @Test func doctorOnFailedTileRequiresConfirmationBeforeForgettingTheShownPin() async throws {
        let fingerprint = String(repeating: "12", count: 32)
        var url: URL?
        try await withWorkspace(configure: { file in
            url = file
            let store = try WorkspaceSettingsStore(url: file)
            let tile = try #require(store.config.tiles.first { $0.id == "vm100" })
            var profile = WorkspaceProfile(tile: tile)
            profile.host = "127.0.0.1"
            profile.certificateSHA256 = fingerprint
            try store.save(profile: profile)
        }) { window in
            let file = try #require(url)
            let content = try #require(window.contentView)
            let grid = try #require(content.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.id == "vm100" })
            try #require(card.tile.username == nil && card.tile.host == "127.0.0.1")
            card.showEnded(.failed("The RDP certificate changed."))
            content.layoutSubtreeIfNeeded()
            @MainActor func doctorButton(_ title: String) throws -> NSButton {
                let pop = try #require(NSApp.windows.first { $0.isVisible && !buttons("Retry", in: $0).isEmpty })
                return try #require(buttons(title, in: pop).first)
            }
            card.doctorButton.performClick(nil)
            let retry = try doctorButton("Retry")
            var logins = 0
            let cancel = Timer(timeInterval: 0.15, repeats: true) { _ in
                MainActor.assumeIsolated {
                    if NSApp.modalWindow != nil { logins += 1 }
                    NSApp.abortModal()
                }
            }
            RunLoop.main.add(cancel, forMode: .modalPanel)
            defer { cancel.invalidate() }
            retry.performClick(nil)
            #expect(logins == 1)
            let live = try attachReady(card, to: window)
            try perform("Connection Doctor", on: card)
            try doctorButton("Retry").performClick(nil)
            #expect(live.disconnected && logins == 2)
            cancel.invalidate()
            try perform("Connection Doctor", on: card)
            try doctorButton("Edit Profile").performClick(nil)
            let editor = try #require(NSApp.windows.first { $0.isVisible && $0.title == "VM Setup" })
            editor.close()
            for choice in ["Cancel", "Forget Certificate"] {
                try perform("Connection Doctor", on: card)
                try doctorButton("Forget Certificate").performClick(nil)
                let sheet = try #require(window.attachedSheet)
                #expect(card.tile.certificateSHA256 == fingerprint)
                let button = try #require(buttons(choice, in: sheet).first)
                button.performClick(nil)
                for _ in 0..<100 where window.attachedSheet != nil { try await Task.sleep(for: .milliseconds(20)) }
                let expected = choice == "Cancel" ? fingerprint : nil
                #expect(card.tile.certificateSHA256 == expected)
                #expect(try WorkspaceSettingsStore(url: file).config.tiles.first { $0.id == "vm100" }?.certificateSHA256 == expected)
            }
        }
    }

    @Test(arguments: [true, false])
    func invalidLegacyDesktopSizeOffersAnActionableDoctorError(_ wide: Bool) async throws {
        try await withWorkspace(configure: { file in
            let store = try WorkspaceSettingsStore(url: file)
            let tile = try #require(store.config.tiles.first { $0.id == "vm100" })
            var profile = WorkspaceProfile(tile: tile)
            profile.host = "127.0.0.1"
            profile.username = ""
            if wide { profile.width = 9000 } else { profile.height = 9000 }
            try store.save(profile: profile)
        }) { window in
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.id == "vm100" })
            try #require(card.tile.host == "127.0.0.1" && card.tile.username == nil)
            let connect = Timer(timeInterval: 0.15, repeats: false) { _ in
                MainActor.assumeIsolated { NSApp.stopModal(withCode: .alertFirstButtonReturn) }
            }
            RunLoop.main.add(connect, forMode: .modalPanel)
            defer { connect.invalidate() }
            card.primary.performClick(nil)
            #expect(!card.doctorButton.isHidden)
            #expect(card.status.stringValue.contains("8192") && card.status.stringValue.contains("VM Setup"))
            #expect(card.primary.title == "Reconnect")
        }
    }

    @Test func bridgeStartupFailureReplacesAPreviousDiagnosticAndOffersRetry() async throws {
        try await withWorkspace(configure: { file in
            let store = try WorkspaceSettingsStore(url: file)
            let tile = try #require(store.config.tiles.first { $0.id == "vm100" })
            var profile = WorkspaceProfile(tile: tile)
            profile.host = "127.0.0.1"
            profile.username = ""
            profile.height = 8193
            try store.save(profile: profile)
        }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.id == "vm100" })
            card.showEnded(.signInRequired)
            shell.startRDP(card.tile, in: card, credentials: (nil, nil))
            #expect(!card.doctorButton.isHidden && !card.needsRDPSignIn)
            #expect(card.primary.title == "Reconnect")
            #expect(card.status.stringValue == "Unable to start connection.")
            let notices = card.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }.map(\.stringValue)
            #expect(!notices.contains("RDP sign-in failed."))
        }
    }

    @Test func consecutiveZoomedSplitJumpsKeepTheLastDesktopOnReturn() async throws {
        try await withWorkspace { window in
            let root = try #require(window.contentView as? WorkspaceContentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let menu = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let sessions = try cards.map { try attachReady($0, to: window) }
            try perform("Pin for Split", on: cards[0])
            try perform("Pin for Split", on: cards[1])
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "2-Up Split"))
            cards[0].zoomButton.performClick(nil)
            for index in [2, 1] {
                menu.performActionForItem(at: menu.indexOfItem(withTitle: "Focus Desktop \(index + 1)"))
                try #require(cards[index].window === window && root.focusedGuest?() == sessions[index].target)
            }
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Overview / Zoom"))
            #expect(cards[0].window === window && cards[1].window === window && cards[2].window == nil)
            #expect(root.focusedGuest?() == sessions[1].target)
        }
    }

    @Test func firstConnectionShowsTheActualFingerprintBeforeSavingTrust() async throws {
        try await withWorkspace(configure: { file in
            let store = try WorkspaceSettingsStore(url: file)
            var profile = WorkspaceProfile(tile: try #require(store.config.tiles.first { $0.kind == .rdp }))
            profile.host = "127.0.0.1"
            profile.port = 3390
            try store.save(profile: profile)
        }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.port == 3390 })
            let peer = ReadySession(id: card.tile.id)
            let pin = String(repeating: "34dc126b", count: 8)
            peer.status = .needsCertificateTrust(pin)
            shell.attach(peer, profile: card.tile)
            for _ in 0..<100 where card.trustButton.isHidden { try await Task.sleep(for: .milliseconds(20)) }
            try #require(!card.trustButton.isHidden)
            root.layoutSubtreeIfNeeded()
            let notice = try #require(card.subviews.compactMap { $0 as? NSTextField }
                .first { !$0.isHidden && $0.stringValue.contains("127.0.0.1:3390") })
            let text = notice.stringValue.lowercased().filter { !$0.isWhitespace && $0 != ":" }
            #expect(text.contains("sha-256") && text.contains(pin))
            #expect(notice.toolTip?.lowercased().contains(pin) == true)
            #expect(notice.frame.maxY <= card.trustButton.frame.minY)
            #expect(notice.frame.height >= notice.intrinsicContentSize.height)
            #expect(card.tile.certificateSHA256 == nil)
            card.primary.performClick(nil)
            #expect(peer.disconnected && card.tile.certificateSHA256 == nil && notice.isHidden)
        }
    }

    @Test func aTrustClickCannotAcceptAReplacementFingerprintBeforeItIsDisplayed() async throws {
        try await withWorkspace(configure: { file in
            let store = try WorkspaceSettingsStore(url: file)
            var profile = WorkspaceProfile(tile: try #require(store.config.tiles.first { $0.kind == .rdp }))
            profile.host = "127.0.0.1"
            profile.width = 65536 // Never start the transport, even if the trust check regresses.
            try store.save(profile: profile)
        }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let grid = try #require(window.contentView?.subviews.compactMap { $0 as? NativeGuestGrid }
                .first { $0.documentView != nil })
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.width == 65536 })
            let peer = ReadySession(id: card.tile.id)
            peer.loginForTrustRetry = (nil, nil, false)
            peer.status = .needsCertificateTrust(String(repeating: "12", count: 32))
            shell.attach(peer, profile: card.tile)
            for _ in 0..<80 where card.trustButton.isHidden { try await Task.sleep(for: .milliseconds(20)) }
            try #require(!card.trustButton.isHidden)
            let replacement = String(repeating: "56", count: 32)
            peer.status = .needsCertificateTrust(replacement)
            let action = try #require(card.trustButton.action)
            #expect(card.trustButton.sendAction(action, to: card.trustButton.target))
            #expect(card.tile.certificateSHA256 == nil && !peer.disconnected)
            let notice = card.subviews.compactMap { $0 as? NSTextField }.first { $0.toolTip?.contains(replacement) == true }
            #expect(notice?.isHidden == false)
        }
    }

    @Test(arguments: [true, false])
    func correctingRejectedPasswordInSetupOnlyClearsThePromptAfterSaving(_ succeeds: Bool) async throws {
        var saves = 0
        try await withWorkspace(configure: { file in
            let store = try WorkspaceSettingsStore(url: file)
            var profile = WorkspaceProfile(tile: try #require(store.config.tiles.first { $0.kind == .rdp }))
            profile.host = "synthetic.invalid"
            profile.username = "fixture"
            profile.certificateSHA256 = String(repeating: "ab", count: 32)
            try store.save(profile: profile)
        }, prepare: { shell in
            shell.savePassword = { secret, tile, user in
                #expect(secret == "replacement" && user == "fixture" && tile.host == "synthetic.invalid")
                saves += 1
                return succeeds ? 0 : -1
            }
        }) { window in
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.host == "synthetic.invalid" })
            card.showEnded(.signInRequired)
            try perform("Edit Profile", on: card)
            let editor = try #require(NSApp.windows.first { $0.isVisible && $0.title == "VM Setup" })
            defer { editor.close() }
            let save = try #require(buttons("Save Profile", in: editor).first)
            save.performClick(nil)
            try #require(card.needsRDPSignIn && saves == 0)
            @MainActor func fields(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(fields) }
            let form = try #require(editor.contentView)
            let password = try #require(fields(form).first { $0.identifier?.rawValue == "vm.password" } as? NSSecureTextField)
            password.stringValue = "replacement"
            let remember = try #require(buttons("Save password in Keychain", in: editor).first)
            remember.state = .on
            save.performClick(nil)
            #expect(saves == 1)
            #expect(card.needsRDPSignIn == !succeeds)
            #expect(card.primary.title == (succeeds ? "Reconnect" : "Sign In…"))
            #expect(!card.hasLiveDesktop)
        }
    }

    @Test func rdpSignInExplainsWindowsAndLinuxAccountsWithoutRequiringSSH() async throws {
        try await withWorkspace(configure: { file in
            let store = try WorkspaceSettingsStore(url: file)
            var profile = WorkspaceProfile(tile: try #require(store.config.tiles.first { $0.kind == .rdp }))
            profile.host = "127.0.0.1"
            profile.username = ""
            try store.save(profile: profile)
        }) { window in
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.host == "127.0.0.1" })
            for rejected in [false, true] {
                if rejected { card.showEnded(.signInRequired) }
                var prompt = ""
                let cancel = Timer(timeInterval: 0.15, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        func labels(_ view: NSView) -> [String] {
                            let field = view as? NSTextField
                            return [field?.stringValue ?? "", field?.placeholderString ?? ""] + view.subviews.flatMap(labels)
                        }
                        if let content = NSApp.modalWindow?.contentView { prompt = labels(content).joined(separator: " ") }
                        NSApp.abortModal()
                    }
                }
                RunLoop.main.add(cancel, forMode: .modalPanel)
                defer { cancel.invalidate() }
                card.primary.performClick(nil)
                #expect(prompt.contains("Windows") && prompt.contains("GNOME") && prompt.contains("KDE"))
                #expect(prompt.contains(#"DOMAIN\user"#) && prompt.contains("user@domain"))
                #expect(!prompt.contains("SSH"))
                #expect(rejected ? prompt.contains("PIN") : prompt.contains("blank"))
            }
        }
    }
}
#endif
