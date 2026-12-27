#if canImport(CSheprdrRDP)
import AppKit
import Testing
@testable import SheprdrCompanion

extension NativeWorkspaceShellTests {
    @Test func globalReconnectSettingDefaultsOnAndPersistsWithoutTouchingOverrides() async throws {
        var location: URL?
        try await withWorkspace(configure: { url in
            location = url
            let store = try WorkspaceSettingsStore(url: url)
            var profile = WorkspaceProfile(tile: try #require(store.config.tiles.last))
            profile.autoReconnect = false
            try store.save(profile: profile)
        }) { _ in
            let file = try #require(location)
            @MainActor func toggle() throws -> NSMenuItem {
                let view = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
                return try #require(view.item(withTitle: "Auto-Reconnect"))
            }
            for enabled in [false, true] {
                let action = try toggle()
                #expect(action.state == (enabled ? .off : .on))
                let menu = try #require(action.menu)
                menu.performActionForItem(at: menu.index(of: action))
                let config = try WorkspaceSettingsStore(url: file).config
                #expect(config.window.autoReconnect == enabled)
                #expect(config.tiles.last?.autoReconnect == false)
                #expect(try toggle().state == (enabled ? .on : .off))
            }
        }
    }

    @Test func manualCancellationInterruptsOnlyItsOwnAutomaticReconnect() async throws {
        try await withWorkspace(configure: { file in
            let store = try WorkspaceSettingsStore(url: file)
            var profile = WorkspaceProfile(tile: try #require(store.config.tiles.first { $0.kind == .rdp }))
            profile.host = "127.0.0.1"
            profile.port = 65534
            try store.save(profile: profile)
        }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let card = cards[0]
            let session = try attachReady(card, to: window)
            session.allowsAutomaticReconnect = true
            var attempts = 0
            shell.attach(session, profile: card.tile, reconnect: { attempts += 1 })
            let other = try attachReady(cards[1], to: window)
            other.allowsAutomaticReconnect = true
            var retries = 0
            shell.attach(other, profile: cards[1].tile, reconnect: { retries += 1 })
            let blocked = try attachReady(cards[2], to: window)
            shell.attach(blocked, profile: cards[2].tile, reconnect: { attempts += 1 })
            blocked.status = .failed("Certificate changed")
            other.status = .failed("Network connection lost")
            session.status = .failed("Network connection lost")
            for _ in 0..<100 where !card.status.stringValue.contains("2s") { try await Task.sleep(for: .milliseconds(10)) }
            #expect(card.primary.title == "Cancel" && card.status.stringValue.contains("2s"))
            #expect(card.status.toolTip?.contains("Network connection lost") == true)
            #expect(session.disconnected)
            if card.primary.title == "Cancel" { card.primary.performClick(nil) }
            #expect(card.primary.title == "Connect")
            #expect(cards[1].primary.title == "Cancel" && cards[2].primary.title == "Reconnect")
            try await Task.sleep(for: .milliseconds(2300))
            #expect(retries == 1)
            #expect(attempts == 0 && card.primary.title == "Connect" && NSApp.modalWindow == nil)
        }
    }

    @Test func recoveryRespectsLivePolicyAndRejectsObsoleteEndpoints() async throws {
        var url: URL?
        try await withWorkspace(configure: { file in
            url = file
            let store = try WorkspaceSettingsStore(url: file)
            for (i, tile) in store.config.tiles.dropFirst().enumerated() {
                var profile = WorkspaceProfile(tile: tile)
                profile.autoReconnect = i == 0 ? false : i == 1 ? nil : true
                try store.save(profile: profile)
            }
        }) { window in
            let file = try #require(url)
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let view = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            var attempts: [String] = []
            for card in cards {
                let session = try attachReady(card, to: window)
                session.allowsAutomaticReconnect = true
                let id = card.tile.id
                shell.attach(session, profile: card.tile, reconnect: { attempts.append(id) })
                session.status = .failed("Host unreachable")
            }
            for _ in 0..<100 where !cards[1].status.stringValue.contains("2s") { try await Task.sleep(for: .milliseconds(15)) }
            #expect(cards[0].primary.title == "Reconnect" && cards[1].primary.title == "Cancel" && cards[2].primary.title == "Cancel")
            let store = try WorkspaceSettingsStore(url: file)
            var changed = WorkspaceProfile(tile: cards[2].tile)
            changed.host = "different.invalid"
            try store.save(profile: changed)
            view.performActionForItem(at: view.indexOfItem(withTitle: "Auto-Reconnect"))
            #expect(cards[1].primary.title == "Connect" && cards[2].primary.title == "Connect")
            for card in cards[1...] {
                let session = try attachReady(card, to: window, generation: 2)
                session.allowsAutomaticReconnect = true
                let id = card.tile.id
                shell.attach(session, profile: card.tile, reconnect: { attempts.append(id) })
                session.status = .failed("Host unreachable")
            }
            for _ in 0..<100 where !cards[2].status.stringValue.contains("2s") { try await Task.sleep(for: .milliseconds(15)) }
            #expect(cards[1].primary.title == "Reconnect" && cards[2].primary.title == "Cancel")
            try await Task.sleep(for: .milliseconds(2300))
            #expect(attempts == [cards[2].tile.id])
        }
    }

    private func closedPort() throws -> (Int32, Int) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        try #require(fd >= 0)
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_len = UInt8(length)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0
            }
        }
        if !bound { close(fd) }
        try #require(bound)
        return (fd, Int(UInt16(bigEndian: address.sin_port)))
    }

    @Test func refusedRDPBacksOffOnlyForReusableLogins() async throws {
        let (fd, port) = try closedPort()
        defer { close(fd) }
        try await withWorkspace(configure: { file in
            let store = try WorkspaceSettingsStore(url: file)
            var profile = WorkspaceProfile(tile: try #require(store.config.tiles.first { $0.kind == .rdp }))
            profile.host = "127.0.0.1"
            profile.port = port
            profile.username = ""
            try store.save(profile: profile)
        }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.host == "127.0.0.1" })
            shell.startRDP(card.tile, in: card, credentials: ("test", "one-connection-only"))
            for _ in 0..<400 where card.primary.title != "Reconnect" { try await Task.sleep(for: .milliseconds(20)) }
            #expect(card.primary.title == "Reconnect")
            shell.startRDP(card.tile, in: card, credentials: (nil, nil))
            for _ in 0..<400 where !card.status.stringValue.contains("2s") { try await Task.sleep(for: .milliseconds(20)) }
            #expect(card.status.stringValue.contains("2s"))
            for _ in 0..<500 where !card.status.stringValue.contains("4s") { try await Task.sleep(for: .milliseconds(20)) }
            #expect(card.status.stringValue.contains("4s"))
            #expect(card.primary.title == "Cancel")
            if card.primary.title == "Cancel" { card.primary.performClick(nil) }
            #expect(card.primary.title == "Connect" && NSApp.modalWindow == nil)
        }
    }

    @Test func sunshineControlRecoversFromNetworkLossButStopsAtIdentityChange() async throws {
        try await withWorkspace { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.kind == .moonlight })
            var attempts = 0
            shell.startMoonlight(card) {
                attempts += 1
                throw attempts == 1 ? SunshineControlError.networkUnavailable : SunshineControlError.changedIdentity
            }
            for _ in 0..<80 where !card.status.stringValue.contains("2s") { try await Task.sleep(for: .milliseconds(10)) }
            #expect(card.status.stringValue.contains("2s") && card.primary.title == "Cancel")
            for _ in 0..<150 where attempts < 2 { try await Task.sleep(for: .milliseconds(20)) }
            #expect(attempts == 2)
            #expect(card.status.toolTip == SunshineControlError.changedIdentity.localizedDescription)
            #expect(card.primary.title == "Reconnect")
            shell.startMoonlight(card) {
                attempts += 1
                throw SunshineControlError.networkUnavailable
            }
            for _ in 0..<80 where !card.status.stringValue.contains("2s") { try await Task.sleep(for: .milliseconds(10)) }
            #expect(card.status.stringValue.contains("2s"))
            if card.primary.title == "Cancel" { card.primary.performClick(nil) }
            try await Task.sleep(for: .milliseconds(2200))
            #expect(attempts == 3 && card.primary.title == "Connect")
        }
    }

    @Test func multipleSunshineTilesPrepareWhileAnotherIsStreamingAndCancelIndependently() async throws {
        try await withWorkspace(configure: { file in
            let store = try WorkspaceSettingsStore(url: file)
            for host in ["two.invalid", "three.invalid"] {
                try store.save(profile: WorkspaceProfile(host: host, kind: .moonlight))
            }
        }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .filter { $0.tile.kind == .moonlight })
            try #require(cards.count == 3)
            let stream = DesktopScreenshotTests.Stream()
            stream.target = .init(id: cards[0].tile.id, generation: 1, transport: .moonlight)
            shell.attach(stream, profile: cards[0].tile)
            var preparing = Set<Int>()
            var attempts = [Int]()
            for index in [1, 2, 1, 0] {
                shell.startMoonlight(cards[index]) {
                    attempts.append(index)
                    preparing.insert(index)
                    defer { preparing.remove(index) }
                    try await Task.sleep(for: .seconds(10))
                    throw SunshineControlError.connectionUnavailable
                }
            }
            for _ in 0..<80 where preparing.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
            #expect(attempts.sorted() == [1, 2])
            try #require(preparing == [1, 2])
            cards[1].primary.performClick(nil)
            for _ in 0..<80 where preparing.contains(1) { try await Task.sleep(for: .milliseconds(10)) }
            #expect(preparing == [2] && cards[2].primary.title == "Cancel")
            #expect(stream.status == .ready)
        }
    }

    @Test func aSunshineRetryLeavesNoStaleCancelActionWhileAnotherStreamIsPreparing() async throws {
        try await withWorkspace(configure: { file in
            try WorkspaceSettingsStore(url: file).save(profile: WorkspaceProfile(host: "second.invalid", kind: .moonlight))
        }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .filter { $0.tile.kind == .moonlight })
            try #require(cards.count == 2)
            let first = cards[0], second = cards[1]
            var attempts = 0
            shell.startMoonlight(first) {
                attempts += 1
                throw attempts == 1 ? SunshineControlError.networkUnavailable : SunshineControlError.connectionUnavailable
            }
            for _ in 0..<80 where !first.status.stringValue.contains("2s") { try await Task.sleep(for: .milliseconds(15)) }
            try #require(first.status.stringValue.contains("2s") && first.primary.title == "Cancel")

            var preparing = false
            shell.startMoonlight(second) {
                preparing = true
                defer { preparing = false }
                try await Task.sleep(for: .seconds(8))
                throw SunshineControlError.connectionUnavailable
            }
            for _ in 0..<80 where !preparing { try await Task.sleep(for: .milliseconds(15)) }
            try #require(preparing)
            try await Task.sleep(for: .milliseconds(2400))
            #expect(["Connect", "Reconnect"].contains(first.primary.title))
            #expect(preparing && second.primary.title == "Cancel")
        }
    }

    @Test func automaticSunshineRetryCannotIssueANewPairingPIN() async throws {
        try await withWorkspace { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.kind == .moonlight })
            var lookups = 0
            var pairings = 0
            shell.connectMoonlight(card, load: { _ in
                lookups += 1
                if lookups == 1 { throw SunshineControlError.networkUnavailable }
                return nil
            }, pair: { _, _ in
                pairings += 1
                throw SunshineControlError.invalidPin
            })
            for _ in 0..<180 where lookups < 2 { try await Task.sleep(for: .milliseconds(20)) }
            #expect(lookups == 2)
            #expect(pairings == 0)
            #expect(card.status.toolTip == SunshineControlError.notPaired.localizedDescription)
            #expect(card.primary.title == "Reconnect")
            shell.connectMoonlight(card, load: { _ in nil }, pair: { _, _ in
                pairings += 1
                throw SunshineControlError.invalidPin
            })
            for _ in 0..<80 where card.primary.title == "Cancel" { try await Task.sleep(for: .milliseconds(10)) }
            #expect(pairings == 1)
            #expect(card.status.toolTip == SunshineControlError.invalidPin.localizedDescription)
        }
    }

    @Test func savedRDPLoginReloadsOnRetryAndStopsIfTheSecretDisappears() async throws {
        let (fd, port) = try closedPort()
        defer { close(fd) }
        try await withWorkspace(configure: { file in
            let store = try WorkspaceSettingsStore(url: file)
            var profile = WorkspaceProfile(tile: try #require(store.config.tiles.first { $0.kind == .rdp }))
            profile.host = "127.0.0.1"
            profile.port = port
            profile.username = "fixture"
            profile.certificateSHA256 = String(repeating: "ab", count: 32)
            try store.save(profile: profile)
        }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.host == "127.0.0.1" })
            var lookups: [String] = []
            shell.lookupPassword = { profile, username in
                lookups.append("\(profile.host ?? ""):\(profile.port ?? 0)/\(username)")
                return lookups.count == 1 ? "mock-secret" : nil
            }
            card.primary.performClick(nil)
            for _ in 0..<520 where lookups.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
            #expect(lookups == Array(repeating: "127.0.0.1:\(port)/fixture", count: 2))
            #expect(card.needsRDPSignIn)
            #expect(card.primary.title == "Sign In…" && NSApp.modalWindow == nil)
            #expect(!card.status.stringValue.contains("mock-secret"))
        }
    }

    @Test(arguments: [true, false])
    func anExplicitlyRememberedPasswordIsAvailableForTheFirstRetry(approved: Bool) async throws {
        let (fd, port) = try closedPort()
        defer { close(fd) }
        try await withWorkspace(configure: { file in
            let store = try WorkspaceSettingsStore(url: file)
            var profile = WorkspaceProfile(tile: try #require(store.config.tiles.first { $0.kind == .rdp }))
            profile.host = "127.0.0.1"
            profile.port = port
            profile.username = "fixture"
            if approved { profile.certificateSHA256 = String(repeating: "ab", count: 32) }
            try store.save(profile: profile)
        }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.host == "127.0.0.1" })
            var saved = false
            shell.lookupPassword = { tile, _ in
                #expect(tile.certificateSHA256 != nil)
                return nil
            }
            shell.savePassword = { password, tile, user in
                saved = password == "test-only" && tile.id == card.tile.id && user == "fixture"
                return 0
            }
            shell.presentAlert = { alert in
                guard let controls = alert.accessoryView?.setupViews,
                      let password = controls.compactMap({ $0 as? NSSecureTextField }).first,
                      let remember = controls.compactMap({ $0 as? NSButton }).first(where: { $0.title == "Save in Keychain" }) else {
                    Issue.record("Missing RDP sign-in controls")
                    return .alertSecondButtonReturn
                }
                password.stringValue = "test-only"
                remember.state = .on
                return .alertFirstButtonReturn
            }
            card.primary.performClick(nil)
            #expect(saved == approved)
            if !approved {
                for _ in 0..<380 where card.primary.title == "Cancel" && !card.status.stringValue.contains("2s") {
                    try await Task.sleep(for: .milliseconds(20))
                }
                #expect(card.primary.title == "Reconnect")
                return
            }
            for _ in 0..<380 where !card.status.stringValue.contains("2s") { try await Task.sleep(for: .milliseconds(20)) }
            #expect(card.status.stringValue.contains("2s"))
            #expect(card.primary.title == "Cancel")
        }
    }

    @Test(arguments: [true, false], [false, true])
    func firstTrustKeepsTheSavedLoginEligibleForReconnect(remember: Bool, editInSetup: Bool) async throws {
        let (fd, port) = try closedPort()
        defer { close(fd) }
        try await withWorkspace(configure: { file in
            let store = try WorkspaceSettingsStore(url: file)
            var profile = WorkspaceProfile(tile: try #require(store.config.tiles.first { $0.kind == .rdp }))
            profile.host = "127.0.0.1"
            profile.port = port
            profile.username = "fixture"
            try store.save(profile: profile)
        }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.host == "127.0.0.1" })
            let pin = String(repeating: "ab", count: 32)
            var savedPins: [String] = []
            shell.savePassword = { secret, tile, username in
                #expect(secret == (editInSetup ? "replacement" : "test-only"))
                #expect(username == "fixture")
                savedPins.append(tile.normalizedCertificateSHA256 ?? "missing")
                return 0
            }
            let pending = ReadySession(id: card.tile.id)
            pending.status = .needsCertificateTrust(pin)
            pending.loginForTrustRetry = ("fixture", "test-only", editInSetup || remember)
            shell.attach(pending, profile: card.tile)
            for _ in 0..<80 where card.trustButton.isHidden { try await Task.sleep(for: .milliseconds(20)) }
            try #require(!card.trustButton.isHidden)
            if editInSetup {
                let menu = try #require(card.makeMenu?())
                let edit = try #require(menu.item(withTitle: "Edit Profile"))
                menu.performActionForItem(at: menu.index(of: edit))
                let editor = try #require(NSApp.windows.first { $0.isVisible && $0.title == "VM Setup" })
                defer { editor.close() }
                let password = try #require(editor.contentView?.setupViews
                    .first { $0.identifier?.rawValue == "vm.password" } as? NSSecureTextField)
                password.stringValue = "replacement"
                let save = try #require(buttons("Save password in Keychain", in: editor).first)
                save.state = remember ? .on : .off
                try #require(buttons("Save Profile", in: editor).first).performClick(nil)
            }
            #expect(savedPins.isEmpty)
            card.trustButton.performClick(nil)
            #expect(pending.disconnected && card.tile.normalizedCertificateSHA256 == pin)
            #expect(savedPins == (remember ? [pin] : []))
            if !remember { return }
            for _ in 0..<390 where !card.status.stringValue.contains("2s") { try await Task.sleep(for: .milliseconds(20)) }
            #expect(card.status.stringValue.contains("2s") && card.primary.title == "Cancel")
        }
    }

    @Test func reachingReadyResetsBackoffAndSupersedesEarlierRetryTasks() async throws {
        try await withWorkspace { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            var attempts = 0
            for card in cards.prefix(2) {
                let session = try attachReady(card, to: window)
                session.allowsAutomaticReconnect = true
                shell.attach(session, profile: card.tile, reconnect: {
                    attempts += 1
                    let next = ReadySession(id: card.tile.id, generation: 2)
                    next.allowsAutomaticReconnect = true
                    shell.attach(next, profile: card.tile)
                    Task {
                        try await Task.sleep(for: .milliseconds(350))
                        next.status = .failed("second outage")
                    }
                })
                session.status = .failed("first outage")
            }
            for _ in 0..<70 where !cards[1].status.stringValue.contains("2s") { try await Task.sleep(for: .milliseconds(20)) }
            try #require(cards[1].status.stringValue.contains("2s"))
            let replacement = try attachReady(cards[1], to: window, generation: 3)
            try await Task.sleep(for: .seconds(2.9))
            #expect(attempts == 1)
            #expect(cards[0].status.toolTip == "second outage")
            #expect(cards[0].status.stringValue.contains("2s"))
            #expect(cards[1].primary.title == "Disconnect" && !replacement.disconnected)
        }
    }

    @Test func sleepAndNetworkRecoveryProbeOnlyReusableSessionsAndRespectManualStop() async throws {
        let (fd, port) = try closedPort()
        defer { close(fd) }
        var accepting = false
        var update: (@MainActor @Sendable (WorkspaceNetwork.Path) -> Void)?
        var stopped = false
        var probes = [String: UInt16]()
        var restarts: [String] = []
        try await withWorkspace(configure: { file in
            let store = try WorkspaceSettingsStore(url: file)
            var profile = WorkspaceProfile(tile: try #require(store.config.tiles.first { $0.kind == .rdp }))
            profile.host = "127.0.0.1"
            profile.port = port
            try store.save(profile: profile)
        }, prepare: { shell in
            shell.network = WorkspaceNetwork(observe: { receive in
                update = receive
                return { stopped = true }
            }, schedule: { _, send in send(); return {} })
            let tcp = shell.recoveryProbe
            shell.recoveryProbe = { host, service in
                probes[host] = service
                if host == "127.0.0.1" {
                    let result = await tcp(host, service)
                    #expect(result == accepting)
                    return result
                }
                return service == 47989
            }
        }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView as? WorkspaceContentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let sessions = try cards.map { try attachReady($0, to: window) }
            for (card, session) in zip(cards, sessions) {
                session.allowsAutomaticReconnect = true
                shell.attach(session, profile: card.tile, reconnect: { restarts.append(card.tile.id) })
            }
            update?(.online([], []))
            cards[0].focusButton.performClick(nil)
            try #require(root.focusedGuest?() == sessions[0].target)
            sessions[2].status = .failed("transport interrupted")
            for _ in 0..<80 where !cards[2].status.stringValue.contains("2s") { try await Task.sleep(for: .milliseconds(10)) }
            try #require(cards[2].status.stringValue.contains("2s"))
            #expect(probes.isEmpty)
            shell.workspaceEvents.post(name: NSWorkspace.willSleepNotification, object: nil)
            #expect(root.focusedGuest?() == nil)
            update?(.offline)
            cards[1].primary.performClick(nil)
            shell.workspaceEvents.post(name: NSWorkspace.didWakeNotification, object: nil)
            try await Task.sleep(for: .milliseconds(2200))
            #expect(restarts.isEmpty && probes.isEmpty)
            #expect(cards[2].status.stringValue.contains("Waiting"))
            update?(.online([], []))
            for _ in 0..<320 where !cards[0].status.stringValue.contains("2s") { try await Task.sleep(for: .milliseconds(15)) }
            #expect(cards[0].status.stringValue.contains("2s"))
            #expect(restarts == [cards[2].tile.id])
            #expect(probes == ["127.0.0.1": UInt16(port), cards[2].tile.host!: 47989])
            try #require(listen(fd, 1) == 0)
            accepting = true
            update?(.offline)
            update?(.online([], []))
            for _ in 0..<320 where restarts.count < 2 { try await Task.sleep(for: .milliseconds(15)) }
            #expect(restarts == [cards[2].tile.id, cards[0].tile.id])
            #expect(sessions.allSatisfy { $0.disconnected })
            #expect(cards[1].primary.title == "Connect")
        }
        #expect(stopped)
    }

    @Test func authenticationFailureDuringAWakeProbeRetiresTheProbeImmediately() async throws {
        try await withWorkspace { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.kind == .rdp })
            var probing = false
            var cancelled = false
            shell.recoveryProbe = { _, _ in
                probing = true
                do { try await Task.sleep(for: .seconds(3)) } catch { cancelled = true }
                return true
            }
            let session = try attachReady(card, to: window)
            shell.attach(session, profile: card.tile, reconnect: { Issue.record("Unexpected sign-in attempt") })
            shell.workspaceEvents.post(name: NSWorkspace.willSleepNotification, object: nil)
            shell.workspaceEvents.post(name: NSWorkspace.didWakeNotification, object: nil)
            for _ in 0..<60 where !probing { try await Task.sleep(for: .milliseconds(20)) }
            try #require(probing)
            session.status = .signInRequired
            for _ in 0..<60 where !cancelled { try await Task.sleep(for: .milliseconds(20)) }
            #expect(cancelled && session.disconnected)
            #expect(card.primary.title == "Sign In…")
        }
    }

    @Test func nativePrivacyChangeCancelsThePendingCLIPRDROfferOnTheLiveHandleOnly() throws {
        let (fd, port) = try closedPort()
        defer { close(fd) }
        let source = WorkspaceSettingsStore.starter + """

        [[tiles]]
        id = "local"
        label = "Test"
        kind = "rdp"
        host = "127.0.0.1"
        port = \(port)
        width = 1024
        height = 768
        """
        let tile = try #require(WorkspaceConfig.load(Data(source.utf8)).tiles.last)
        let session = try #require(RDPDesktopSession(tile: tile, generation: 9, username: nil, password: nil))
        let cancel = session.cancelPaste
        var cancelled = 0
        session.cancelPaste = { pointer in
            cancelled += 1
            cancel(pointer)
        }
        let native: any RDPClipboardSession = session
        native.revokeClipboardOffer()
        #expect(cancelled == 1)
        session.disconnect()
        native.revokeClipboardOffer()
        #expect(cancelled == 1)
    }

    @Test func nativeRDPInitializesDisplayControlFromTheProfile() async throws {
        let (fd, port) = try closedPort()
        defer { close(fd) }
        try await withWorkspace(configure: { file in
            let store = try WorkspaceSettingsStore(url: file)
            for tile in store.config.tiles where tile.kind == .rdp {
                var profile = WorkspaceProfile(tile: tile)
                profile.host = "127.0.0.1"
                profile.port = port
                if tile.id == "vm104" { profile.dynamicResolution = false }
                try store.save(profile: profile)
            }
        }) { window in
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            for card in cards where card.tile.kind == .rdp {
                try #require(card.tile.host == "127.0.0.1" && card.tile.port == port)
                let session = try #require(RDPDesktopSession(tile: card.tile, generation: 1, username: nil, password: nil))
                defer { session.disconnect() }
                #expect(session.display.dynamicResolution == (card.tile.id != "vm104"))
            }
        }
    }

    @Test func anRDPRetryDoesNotBlockAnUnrelatedSunshineLaunch() async throws {
        try await withWorkspace { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let desktop = try attachReady(cards[0], to: window)
            desktop.allowsAutomaticReconnect = true
            shell.attach(desktop, profile: cards[0].tile, reconnect: { Issue.record("Cancelled reconnect ran") })
            desktop.status = .failed("transport dropped")
            for _ in 0..<60 where !cards[0].status.stringValue.contains("2s") { try await Task.sleep(for: .milliseconds(15)) }
            try #require(cards[0].status.stringValue.contains("2s"))
            var prepared = false
            shell.startMoonlight(cards[2]) {
                prepared = true
                throw SunshineControlError.changedIdentity
            }
            try await Task.sleep(for: .milliseconds(150))
            #expect(prepared)
            #expect(cards[2].status.toolTip == SunshineControlError.changedIdentity.localizedDescription)
            #expect(cards[0].primary.title == "Cancel")
            cards[0].primary.performClick(nil)
            #expect(cards[0].primary.title == "Connect")
        }
    }

    @Test func changingRetryPolicyDoesNotDisconnectAReadyGuestOrCancelAManualSunshineStart() async throws {
        try await withWorkspace { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let view = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            let live = try attachReady(cards[0], to: window)
            var probing = false, cancelled = false, starting = false, stopped = false
            shell.recoveryProbe = { _, _ in
                probing = true
                do { try await Task.sleep(for: .seconds(4)) } catch { cancelled = true }
                return true
            }
            shell.attach(live, profile: cards[0].tile, reconnect: { Issue.record("Unwanted retry") })
            shell.startMoonlight(cards[2]) {
                starting = true
                defer { stopped = true }
                try await Task.sleep(for: .seconds(4))
                throw SunshineControlError.connectionUnavailable
            }
            shell.workspaceEvents.post(name: NSWorkspace.willSleepNotification, object: nil)
            shell.workspaceEvents.post(name: NSWorkspace.didWakeNotification, object: nil)
            for _ in 0..<60 where !probing || !starting { try await Task.sleep(for: .milliseconds(15)) }
            try #require(probing && starting)
            for _ in 0..<60 where cards[0].primary.title != "Disconnect" { try await Task.sleep(for: .milliseconds(15)) }
            try #require(cards[0].primary.title == "Disconnect")
            view.performActionForItem(at: view.indexOfItem(withTitle: "Auto-Reconnect"))
            for _ in 0..<60 where !cancelled { try await Task.sleep(for: .milliseconds(15)) }
            #expect(cancelled && !live.disconnected && !stopped)
            #expect(cards[0].primary.title == "Disconnect")
            #expect(cards[2].primary.title == "Cancel")
            cards[1].onRename?("Different tile")
            try await Task.sleep(for: .milliseconds(150))
            #expect(!live.disconnected && !stopped)
            if cards[2].primary.title == "Cancel" { cards[2].primary.performClick(nil) }
            for _ in 0..<60 where !stopped { try await Task.sleep(for: .milliseconds(15)) }
            #expect(stopped)
        }
    }

    @Test(arguments: ["fps", "width", "height"])
    func sunshineRetryRetiresThePreviousStreamMode(_ field: String) async throws {
        var url: URL?
        try await withWorkspace(configure: { url = $0 }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.kind == .moonlight })
            let view = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            var attempts = 0
            shell.startMoonlight(card) {
                attempts += 1
                throw SunshineControlError.networkUnavailable
            }
            for _ in 0..<70 where !card.status.stringValue.contains("2s") { try await Task.sleep(for: .milliseconds(15)) }
            try #require(card.status.stringValue.contains("2s"))
            var profile = WorkspaceProfile(tile: card.tile)
            switch field {
            case "fps": profile.fps = profile.fps == 30 ? 60 : 30
            case "width": profile.width += 16
            default: profile.height += 16
            }
            try WorkspaceSettingsStore(url: #require(url)).save(profile: profile)
            view.performActionForItem(at: view.indexOfItem(withTitle: "Use ⌘1–9 to Focus Desktops"))
            #expect(WorkspaceProfile(tile: card.tile).fields[field] == profile.fields[field])
            #expect(card.primary.title == "Connect")
            try await Task.sleep(for: .milliseconds(2200))
            #expect(attempts == 1)
        }
    }

    @Test func sunshineReplacementWaitsForNativeTeardownAndCanBeCancelled() async throws {
        try await withWorkspace { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.kind == .moonlight })
            var stream: MoonlightRetirement.Lifetime? = MoonlightDesktopSession.retirement.hold(for: card.tile.id) {}
            try #require(stream != nil)
            var attempts: [Int] = []
            for attempt in 1...2 {
                shell.startMoonlight(card) {
                    attempts.append(attempt)
                    throw SunshineControlError.connectionUnavailable
                }
                try await Task.sleep(for: .milliseconds(120))
                #expect(attempts.isEmpty)
                #expect(card.primary.title == "Cancel")
                if attempt == 1 && card.primary.title == "Cancel" { card.primary.performClick(nil) }
            }
            stream = nil
            for _ in 0..<60 where attempts.isEmpty { try await Task.sleep(for: .milliseconds(15)) }
            #expect(attempts == [2])
            #expect(card.primary.title == "Reconnect")
        }
    }

    @Test func rejectedRDPConstructionCannotLeaveAReusableLoginForAnotherConnection() async throws {
        try await withWorkspace(configure: { file in
            let store = try WorkspaceSettingsStore(url: file)
            let tile = try #require(store.config.tiles.first { $0.kind == .rdp })
            var profile = WorkspaceProfile(tile: tile)
            profile.host = "127.0.0.1"
            profile.width = 65536
            try store.save(profile: profile)
        }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.kind == .rdp })
            try #require(card.tile.width == 65536 && card.tile.host == "127.0.0.1")
            let original = try attachReady(card, to: window)
            original.allowsAutomaticReconnect = true
            shell.attach(original, profile: card.tile) {
                shell.startRDP(card.tile, in: card, credentials: (nil, nil))
            }
            original.status = .failed("Temporary outage")
            for _ in 0..<200 where card.status.stringValue != "Unable to start connection." {
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(card.status.stringValue == "Unable to start connection.")
            let replacement = try attachReady(card, to: window, generation: 2)
            replacement.allowsAutomaticReconnect = true
            replacement.status = .failed("Lost connection")
            for _ in 0..<80 where !replacement.disconnected { try await Task.sleep(for: .milliseconds(15)) }
            #expect(replacement.disconnected)
            #expect(card.primary.title == "Reconnect")
            #expect(card.status.stringValue == "Lost connection")
        }
    }
}
#endif
