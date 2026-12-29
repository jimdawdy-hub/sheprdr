#if canImport(CSheprdrRDP)
import AppKit
import CSheprdrRDP
import Testing
@testable import SheprdrCompanion

@MainActor private final class FullScreenEntry: NSObject {
    var finished = false
    init(_ window: NSWindow) {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(finish),
                                               name: NSWindow.didEnterFullScreenNotification, object: window)
    }
    @objc private func finish(_ notification: Notification) { finished = true }
}

// WindowServer can cover every window during a test run. Drive both states explicitly.
final class PresentationTestWindow: NSWindow {
    var covered = false
    override var occlusionState: NSWindow.OcclusionState { covered ? [] : .visible }
}

// Keep simulated lock events inside the test process.
private final class TestScreenEvents: NotificationCenter, ScreenLockNotifications, @unchecked Sendable {
    private(set) var delivery: DistributedNotificationCenter.SuspensionBehavior?

    func addObserver(_ observer: Any, selector: Selector, name: Notification.Name?,
                     object: String?, suspensionBehavior: DistributedNotificationCenter.SuspensionBehavior) {
        delivery = suspensionBehavior
        super.addObserver(observer, selector: selector, name: name, object: object)
    }
}

@Suite(.serialized) @MainActor
struct NativeWorkspaceShellTests {
    final class ReadySession: NativeDesktopSession {
        let target: DesktopInputTarget
        var status = NativeDesktopStatus.ready
        var allowsAutomaticReconnect = false
        var loginForTrustRetry: (username: String?, password: String?, remember: Bool)?
        var keys: [String] = []
        init(id: String = "test", generation: UInt64 = 1, transport: DesktopInputTarget.Transport = .rdp) {
            target = DesktopInputTarget(id: id, generation: generation, transport: transport)
        }
        var presentations = 0
        var revision: UInt64 = 1
        var damageTimestamp: TimeInterval?
        var observations = 0
        var lastDamageTime: TimeInterval? {
            observations += 1
            return damageTimestamp
        }
        var revisionReads = 0
        var resizes: [CGSize] = []
        func requestResize(width: Int, height: Int) {
            resizes.append(CGSize(width: width, height: height))
        }
        var frameRevision: UInt64 {
            revisionReads += 1
            return revision
        }
        func present(in view: NativeGuestView) { presentations += 1 }
        var typed: [String] = []
        func paste(_ text: GuestPasteText, terminal: Bool) async throws { typed.append(text.text) }
        func key(_ code: UInt16, down: Bool, repeated: Bool) { keys.append("\(code):\(down ? "down" : "up")") }
        var pointers: [GuestPointerEvent] = []
        func pointer(_ event: GuestPointerEvent) { pointers.append(event) }
        var synchronizedCaps = [Bool]()
        func synchronizeKeys(capsLock: Bool) { synchronizedCaps.append(capsLock) }
        var audioEvents = [Bool]()
        var microphone: MediaRoute?
        var camera: MediaRoute?
        func setAudioEnabled(_ enabled: Bool) { audioEvents.append(enabled) }
        var disconnected = false
        func disconnect() { disconnected = true }
    }

    @Test(.enabled(if: CGSessionCopyCurrentDictionary() != nil, "Requires a graphical login."))
    func guestFramesFollowVisibility() async throws {
        try await withWorkspace(controlledVisibility: true) { window in
            let content = try #require(window.contentView)
            let grid = try #require(content.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.kind == .rdp })
            let clip = NSClipView(frame: NSRect(x: 0, y: 0, width: 350, height: 350))
            content.addSubview(clip)
            let canvas = NSView(frame: NSRect(x: 0, y: 0, width: 700, height: 350))
            clip.documentView = canvas
            let tile = NativeTileCard(tile: card.tile)
            tile.frame = clip.bounds
            canvas.addSubview(tile)
            tile.layoutSubtreeIfNeeded()
            let video = try #require(tile.video)
            let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            video.presentRDP(try #require(context.makeImage()), revision: 1)
            for _ in 0..<100 where !window.occlusionState.contains(.visible) {
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(window.occlusionState.contains(.visible))
            video.display()
            let session = ReadySession()
            try #require(await video.frameSample(for: session.target) != nil)
            clip.scroll(to: NSPoint(x: 350, y: 0))
            try #require(video.visibleRect.intersection(video.bounds).isEmpty)
            #expect(!video.isVisibleForPresentation)
            tile.showConnecting()
            for _ in 0..<30 { tile.showReady(session) }
            #expect(session.presentations == 0)
            #expect(tile.primary.title == "Disconnect")
            #expect(await video.frameSample(for: session.target) == nil)
            clip.scroll(to: .zero)
            tile.showReady(session)
            #expect(session.presentations == 1)
            #expect(await video.frameSample(for: session.target) != nil)
            canvas.isHidden = true
            tile.showReady(session)
            #expect(session.presentations == 1)
            canvas.isHidden = false
            tile.removeFromSuperview()
            tile.showReady(session)
            #expect(session.presentations == 1)
        }
    }

    @Test func presentationTracksTheActualWindowServerState() async throws {
        try await withWorkspace { window in
            let root = try #require(window.contentView)
            root.layoutSubtreeIfNeeded()
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let video = try #require(cards.first?.video)
            try #require(!(window is PresentationTestWindow) && window.isVisible)
            try #require(!video.visibleRect.intersection(video.bounds).isEmpty)
            #expect(video.isVisibleForPresentation == window.occlusionState.contains(.visible))
            window.orderOut(nil)
            #expect(!video.isVisibleForPresentation)
        }
    }

    @Test func coveringAnOrderedWindowPausesAudioAndFramesUntilUncovered() async throws {
        try await withWorkspace(controlledVisibility: true) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let card = try #require(cards.first)
            let peer = try attachReady(card, to: window)
            shell.frames?.fire()
            card.speakerButton.performClick(nil)
            try #require(peer.audioEvents == [true])
            let fixture = try #require(window as? PresentationTestWindow)
            let count = peer.presentations
            fixture.covered = true
            peer.revision += 1
            shell.frames?.fire()
            #expect(window.isVisible && !window.isMiniaturized)
            #expect(peer.audioEvents == [true, false])
            #expect(peer.presentations == count)
            fixture.covered = false
            shell.frames?.fire()
            #expect(peer.audioEvents == [true, false, true])
            #expect(peer.presentations == count + 1)
        }
    }

    @Test func guestPasteChecksUtf8LimitAndEncodesRDPUnicodeText() throws {
        let sample = "é\r\n🖥\rB\n"
        let value = try GuestPasteText(sample, limit: sample.utf8.count)
        #expect(value.text == sample)
        #expect(String(data: value.rdpData, encoding: .utf16LittleEndian) == "é\r\n🖥\r\nB\r\n\0")
        #expect(throws: GuestPasteError.tooLarge) { try GuestPasteText(sample, limit: sample.utf8.count - 1) }
        #expect(throws: GuestPasteError.noText) { try GuestPasteText(nil, limit: 1024) }
        #expect(throws: GuestPasteError.unsupportedText) { try GuestPasteText("a\0b", limit: 1024) }
    }

    @Test func hidingTheAppEndsLocalMicrophoneTestingEvenDuringPermission() async throws {
        let input = TestMicrophone()
        try await withWorkspace(prepare: { $0.microphone.input = input }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let delegate: NSApplicationDelegate = shell
            let hidden = Notification(name: NSApplication.didHideNotification, object: NSApp)
            shell.microphone.startTest(input.usb) { _ in }
            delegate.applicationDidHide?(hidden)
            input.requests[0](true)
            try #require(!input.running && !shell.microphone.testing)
            shell.microphone.startTest(input.usb) { _ in }
            input.requests[1](true)
            #expect(input.running)
            delegate.applicationDidHide?(hidden)
            #expect(!input.running && !shell.microphone.testing)
        }
    }

    @Test func mediaSettingsRequireExplicitTestingAndStopOnTabChange() async throws {
        let input = TestMicrophone()
        let camera = TestCamera()
        try await withWorkspace(prepare: { $0.microphone.input = input; $0.camera.input = camera }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let settings = try #require(buttons("Settings", in: window).first)
            settings.performClick(nil)
            let editor = try #require(NSApp.windows.first { $0.title == "VM Setup" && $0.isVisible })
            defer { editor.close() }
            @MainActor func tabs(_ view: NSView) -> NSSegmentedControl? {
                if let control = view as? NSSegmentedControl, control.segmentCount == 5 { return control }
                for child in view.subviews { if let control = tabs(child) { return control } }
                return nil
            }
            let bar = try #require(editor.contentView.flatMap(tabs))
            bar.selectedSegment = 4
            _ = bar.sendAction(bar.action, to: bar.target)
            #expect(editor.title == "Audio & Video" && input.requests.isEmpty)
            let cameraEnable = try #require(buttons("Enable camera sharing on new RDP connections", in: editor).first)
            #expect(cameraEnable.state == .off && camera.requests.isEmpty)
            cameraEnable.performClick(nil)
            #expect(shell.camera.enabled && camera.requests.isEmpty)
            let preview = try #require(buttons("Preview Camera", in: editor).first)
            preview.performClick(nil)
            try #require(camera.requests.count == 1)
            camera.requests[0](true)
            #expect(camera.running && camera.starts.first?.2 == nil && shell.camera.owner == nil)
            let enable = try #require(buttons("Enable microphone sharing on new RDP connections", in: editor).first)
            #expect(enable.state == .off)
            enable.performClick(nil)
            #expect(shell.microphone.enabled && input.requests.isEmpty)
            let test = try #require(buttons("Test Microphone", in: editor).first)
            test.performClick(nil)
            try #require(input.requests.count == 1)
            input.requests[0](true)
            #expect(input.running && shell.microphone.owner == nil)
            let reopened = try #require(editor.contentView.flatMap(tabs))
            reopened.selectedSegment = 1
            _ = reopened.sendAction(reopened.action, to: reopened.target)
            #expect(!input.running && !shell.microphone.testing)
            #expect(!camera.running && !shell.camera.previewing)
        }
    }

    @Test(arguments: [false, true])
    func cameraButtonConfirmsAndLockStopsEvenDuringPermission(pending: Bool) async throws {
        let input = TestCamera()
        let screen = TestScreenEvents()
        try await withWorkspace(prepare: { shell in
            shell.camera.input = input
            shell.camera.enabled = true
            shell.screenEvents = screen
            shell.presentAlert = { alert in
                #expect(alert.messageText.contains(input.usb.name))
                return .alertFirstButtonReturn
            }
        }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let grid = try #require(window.contentView?.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }.first { $0.tile.kind == .rdp })
            let session = try attachReady(card, to: window)
            let route = try #require(shell.microphone.routeForConnection(card.tile.id, generation: 1, cameraEnabled: true))
            session.camera = route
            #expect(input.requests.isEmpty && !card.cameraButton.isHidden)
            card.cameraButton.performClick(nil)
            let reply = try #require(input.requests.first)
            let banner = try #require(window.contentView?.subviews.compactMap { $0 as? NSButton }
                .first { $0.title.contains("Stop All") && $0.title.contains(card.tile.label) })
            #expect(!banner.isHidden && card.cameraButton.toolTip?.contains("Waiting") == true)
            if !pending {
                reply(true)
                #expect(!input.running && shell.camera.state == .waitingForDesktop)
                let grant = sheprdr_media_status(route.raw, SHEPRDR_CAMERA).grant
                try #require(sheprdr_media_guest_open_camera(route.raw, grant) != 0)
                shell.camera.refresh()
                #expect(input.running && card.cameraButton.toolTip?.contains("Capturing") == true)
                card.speakerButton.performClick(nil)
                #expect(input.running)
            }
            screen.post(name: .init("com.apple.screenIsLocked"), object: nil)
            if pending { reply(true) }
            #expect(!input.running && shell.camera.owner == nil && banner.isHidden)
            #expect(sheprdr_media_status(route.raw, SHEPRDR_CAMERA).grant == 0)
        }
    }

    @Test func stopAllNamesAndRevokesIndependentlyRoutedDevices() async throws {
        let input = TestCamera()
        let mic = TestMicrophone()
        try await withWorkspace(prepare: { workspace in
            workspace.microphone.input = mic
            workspace.camera.input = input
            workspace.camera.enabled = true
        }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let audio = try #require(shell.microphone.connect("audio", generation: 1))
            let video = try #require(shell.microphone.routeForConnection("video", generation: 1, cameraEnabled: true))
            shell.microphone.share(audio, label: "Office", device: mic.usb) { _ in true }
            shell.camera.share(video, label: "Laptop", device: input.usb) { _ in true }
            mic.requests[0](true)
            input.requests[0](true)
            let banner = try #require(window.contentView?.subviews.compactMap { $0 as? NSButton }
                .first { $0.title.contains("Stop All") && $0.title.contains("Office") && $0.title.contains("Laptop") })
            banner.performClick(nil)
            #expect(banner.isHidden && shell.microphone.owner == nil && shell.camera.owner == nil)
            #expect(sheprdr_media_status(audio.raw, SHEPRDR_MICROPHONE).grant == 0)
            #expect(sheprdr_media_status(video.raw, SHEPRDR_CAMERA).grant == 0)
        }
    }

    @Test func microphoneNamesItsDesktopAndSurvivesFocusMuteAndPopOutUntilSleep() async throws {
        let input = TestMicrophone()
        try await withWorkspace(prepare: { workspace in
            workspace.microphone.input = input
            workspace.microphone.enabled = true
            workspace.presentAlert = { _ in .alertFirstButtonReturn }
        }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let grid = try #require(window.contentView?.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let rdp = cards.filter { $0.tile.kind == .rdp }
            try #require(rdp.count >= 2)
            let first = rdp[0]
            let session = try attachReady(first, to: window)
            let route = try #require(shell.microphone.connect(first.tile.id, generation: 1))
            session.microphone = route
            _ = try attachReady(rdp[1], to: window)
            #expect(input.requests.isEmpty)
            #expect(sheprdr_media_guest_open_microphone(route.raw, 44100, 441) != 0)
            first.microphoneButton.performClick(nil)
            try #require(input.requests.count == 1)
            #expect(first.microphoneButton.toolTip?.contains("Waiting") == true)
            input.requests[0](true)
            #expect(input.running)
            let banner = try #require(window.contentView?.subviews.compactMap { $0 as? NSButton }
                .first { $0.title.contains("Stop All") && $0.title.contains(first.tile.label) })
            #expect(!banner.isHidden)
            first.speakerButton.performClick(nil)
            first.speakerButton.performClick(nil)
            rdp[1].focusButton.performClick(nil)
            first.popOutButton.performClick(nil)
            let detached = try #require(first.window)
            #expect(detached !== window && input.running && input.stops == 0)
            #expect(first.microphoneButton.toolTip?.contains("Capturing") == true)
            shell.workspaceEvents.post(name: NSWorkspace.willSleepNotification, object: nil)
            #expect(!input.running && banner.isHidden)
            shell.workspaceEvents.post(name: NSWorkspace.didWakeNotification, object: nil)
            #expect(shell.microphone.state == .off && input.starts.count == 1)
            detached.close()
        }
    }

    @Test(arguments: [false, true])
    func screenLockRevokesMicrophoneEvenDuringPermissionPrompt(permissionPending: Bool) async throws {
        let input = TestMicrophone()
        let screen = TestScreenEvents()
        try await withWorkspace(prepare: { workspace in
            workspace.microphone.input = input
            workspace.screenEvents = screen
        }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let mic = shell.microphone
            let route = try #require(mic.connect("office", generation: 1))
            try #require(sheprdr_media_guest_open_microphone(route.raw, 44100, 441) != 0)
            mic.share(route, label: "Office", device: input.builtIn) { _ in true }
            let answer = try #require(input.requests.first)
            if !permissionPending { answer(true) }
            try #require(mic.state == (permissionPending ? .waiting : .capturing))

            // AppKit can suspend ordinary distributed notifications as soon
            // as another app, including the permission dialog, takes focus.
            shell.applicationDidResignActive(.init(name: NSApplication.didResignActiveNotification))
            try #require(mic.state != .off)
            #expect(screen.delivery == .deliverImmediately)
            screen.post(name: .init("com.apple.screenIsLocked"), object: nil)
            #expect(mic.state == .off && !input.running)
            #expect(sheprdr_media_status(route.raw, SHEPRDR_MICROPHONE).grant == 0)
            screen.post(name: .init("com.apple.screenIsUnlocked"), object: nil)
            if permissionPending { answer(true) }
            mic.refresh()
            #expect(mic.state == .off && mic.owner == nil && !input.running)
            #expect(input.requests.count == 1)
            #expect(input.starts.count == (permissionPending ? 0 : 1))
        }
    }

    @Test func screenLockAlsoStopsTheLocalMeterUntilAnotherExplicitTest() async throws {
        let input = TestMicrophone()
        let screen = TestScreenEvents()
        try await withWorkspace(prepare: { workspace in
            workspace.microphone.input = input
            workspace.screenEvents = screen
        }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let mic = shell.microphone
            mic.startTest(input.builtIn) { _ in }
            input.requests[0](true)
            try #require(input.running && mic.testing)
            screen.post(name: .init("com.apple.screenIsLocked"), object: nil)
            #expect(!input.running && !mic.testing)
            screen.post(name: .init("com.apple.screenIsUnlocked"), object: nil)
            #expect(input.starts.count == 1 && !mic.testing)
            mic.startTest(input.builtIn) { _ in }
            input.requests[1](true)
            #expect(input.running && mic.testing)
        }
    }

    @Test(arguments: [MicrophoneProblem.permission, .device, .outputChanged, .capture, .channel])
    func microphoneWarningsLetMainActorWorkContinue(problem: MicrophoneProblem) async throws {
        try await withWorkspace(prepare: { shell in
            shell.presentAlert = { _ in
                Issue.record("A synchronous warning blocks pending pastes and reconnects")
                return .alertSecondButtonReturn
            }
        }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            shell.microphone.onProblem(problem)
            defer { if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .alertSecondButtonReturn) } }
            await Task.yield()
            #expect(NSApp.modalWindow == nil)
            #expect(window.attachedSheet == nil)
            let dismiss = try #require(buttons("Dismiss", in: window).first)
            #expect(!buttons("Open System Settings", in: window).isEmpty == (problem == .permission))
            dismiss.performClick(nil)
            #expect(buttons("Dismiss", in: window).isEmpty)
        }
    }

    @Test func deniedLocalMeterOffersSystemSettingsInTheSettingsWindow() async throws {
        let input = TestMicrophone()
        try await withWorkspace(prepare: { $0.microphone.input = input }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let settings = try #require(buttons("Settings", in: window).first)
            settings.performClick(nil)
            let editor = try #require(NSApp.windows.first { $0.title == "VM Setup" && $0.isVisible })
            defer { editor.close() }
            shell.microphone.startTest(input.builtIn) { _ in }
            input.requests[0](false)
            let sheet = try #require(editor.attachedSheet)
            defer { editor.endSheet(sheet, returnCode: .alertSecondButtonReturn) }
            #expect(!buttons("Open System Settings", in: sheet).isEmpty)
            #expect(window.attachedSheet == nil && !input.running)
        }
    }

    @Test func microphoneWarningKeepsTheFocusedGuestAndAllowsPasteAndRetry() async throws {
        try await withWorkspace { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let root = try #require(window.contentView as? WorkspaceContentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .filter { $0.tile.kind == .rdp })
            try #require(cards.count >= 2)
            let retry = try attachReady(cards[0], to: window)
            var reconnected = false
            shell.recoveryProbe = { _, _ in true }
            shell.attach(retry, profile: cards[0].tile, reconnect: { reconnected = true })
            let active = try attachReady(cards[1], to: window)
            cards[1].focusButton.performClick(nil)
            try #require(root.focusedGuest?() == active.target)
            shell.pasteboard.clearContents()
            shell.pasteboard.setString("pending", forType: .string)
            root.paste(nil)
            shell.microphone.onProblem(.device)
            defer { if let sheet = window.attachedSheet { window.endSheet(sheet) } }
            shell.workspaceEvents.post(name: NSWorkspace.didWakeNotification, object: nil)
            for _ in 0..<80 where active.typed.isEmpty || !reconnected {
                try await Task.sleep(for: .milliseconds(15))
            }
            #expect(reconnected && retry.disconnected)
            #expect(active.typed == ["pending"])
            #expect(window.attachedSheet == nil)
            #expect(root.focusedGuest?() == active.target)
        }
    }

    @Test func aConflictingSavedMicShortcutOffersKeybindingsWithoutErasingIt() async throws {
        let saved: [MediaCommand: String] = [.share: "ctrl+opt+shift+z", .stop: "ctrl+cmd+m"]
        try await withWorkspace(prepare: { $0.microphone.shortcuts = saved }) { window in
            let shell = try #require(window.delegate as? NativeWorkspace)
            let sheet = try #require(window.attachedSheet)
            defer { window.endSheet(sheet, returnCode: .alertSecondButtonReturn) }
            #expect(!buttons("Edit Keybindings…", in: sheet).isEmpty)
            #expect(shell.microphone.shortcuts == saved)
        }
    }

    @Test func editMenuPastesOnlyWhenTheWorkspaceHasAGuestTarget() async throws {
        try await withWorkspace { window in
            let content = try #require(window.contentView as? WorkspaceContentView)
            let edit = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "Edit" })
            let item = try #require(edit.item(withTitle: "Paste"))
            let action = try #require(item.action)
            #expect(item.target == nil)
            #expect(!content.validateUserInterfaceItem(item))
            var received: [DesktopInputTarget] = []
            content.onPaste = { received.append($0) }
            let target = DesktopInputTarget(id: "test", generation: 42, transport: .rdp)
            content.focusedGuest = { target }
            #expect(content.validateUserInterfaceItem(item))
            #expect(content.tryToPerform(action, with: item))
            content.focusedGuest = { nil }
            _ = content.tryToPerform(action, with: item)
            #expect(received == [target])
        }
    }
    @discardableResult
    func attachReady(_ card: NativeTileCard, to window: NSWindow, generation: UInt64 = 1,
                     transport: DesktopInputTarget.Transport = .rdp) throws -> ReadySession {
        let shell = try #require(window.delegate as? NativeWorkspace)
        let session = ReadySession(id: card.tile.id, generation: generation, transport: transport)
        let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        card.video?.presentRDP(try #require(context.makeImage()), revision: 1)
        card.hasLiveDesktop = true
        shell.attach(session, profile: card.tile)
        return session
    }

    func withWorkspace(observer: String = "/usr/bin/false", controlledVisibility: Bool = false,
                       configure: (URL) throws -> Void = { _ in },
                       prepare: (NativeWorkspace) -> Void = { _ in },
                       _ run: @MainActor (NSWindow) async throws -> Void) async throws {
        let app = NSApplication.shared
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("config.example.toml")
        let text = try String(contentsOf: source, encoding: .utf8).components(separatedBy: "\n")
            .filter { !$0.hasPrefix("ssh_target =") }.joined(separator: "\n")
            .replacingOccurrences(of: "~/.local/bin/cotal", with: observer)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config.toml")
        try Data(text.utf8).write(to: file)
        try configure(file)
        let suite = "SheprdrTests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let shell = try NativeWorkspace(store: WorkspaceSettingsStore(url: file), defaults: defaults, pasteboard: board)
        if controlledVisibility {
            shell.makeWindow = PresentationTestWindow.init(contentRect:styleMask:backing:defer:)
        }
        shell.lookupPassword = { _, _ in nil }
        shell.savePassword = { _, _, _ in Issue.record("Unexpected password write"); return -1 }
        shell.workspaceEvents = NotificationCenter()
        shell.network = WorkspaceNetwork(observe: { _ in {} }, schedule: { _, _ in {} })
        prepare(shell)
        let notification = Notification(name: NSApplication.didFinishLaunchingNotification)
        shell.applicationDidFinishLaunching(notification)
        #expect(!WorkspaceFirstUse.shouldOpenSetup(at: file.resolvingSymlinksInPath(), hasGuests: false, defaults: defaults))
        defer { shell.applicationWillTerminate(notification) }
        let window = try #require(app.windows.first { $0.delegate === shell && $0.title == "Sheprdr" })
        defer { window.orderOut(nil) }
        try await run(window)
    }

    func buttons(_ title: String, in window: NSWindow) -> [NSButton] {
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        guard let root = window.contentView else { return [] }
        return descendants(root).compactMap { $0 as? NSButton }.filter { $0.title == title }
    }

    @Test func watchFollowsTheIntegrationsToggleWithoutRelaunching() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let exe = directory.appendingPathComponent("test-observer")
        let log = exe.appendingPathExtension("pid")
        try "#!/bin/sh\necho $$ >> \"$0.pid\"\nexec /bin/sleep 20\n".write(to: exe, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: exe.path)
        try await withWorkspace(observer: exe.path) { window in
            try await Task.sleep(for: .milliseconds(150))
            #expect(!FileManager.default.fileExists(atPath: log.path))
            let settings = try #require(buttons("Settings", in: window).first)
            settings.performClick(nil)
            let setup = try #require(NSApp.windows.first { $0.title == "VM Setup" && $0.isVisible })
            defer { setup.close() }
            @MainActor func find<T: NSView>(_ type: T.Type, _ view: NSView, _ id: String? = nil) -> T? {
                if let control = view as? T, id == nil || control.identifier?.rawValue == id { return control }
                return view.subviews.compactMap { find(type, $0, id) }.first
            }
            let content = try #require(setup.contentView)
            let tabs = try #require(find(NSSegmentedControl.self, content))
            tabs.selectedSegment = 2
            tabs.sendAction(tabs.action, to: tabs.target)
            let pane = try #require(setup.contentView)
            let toggle = try #require(find(NSButton.self, pane, "cotal.enabled"))
            let save = try #require(find(NSButton.self, pane, "cotal.save"))
            toggle.performClick(nil)
            save.performClick(nil)
            for _ in 0..<100 where !FileManager.default.fileExists(atPath: log.path) {
                try await Task.sleep(for: .milliseconds(20))
            }
            let pids = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").compactMap { Int32($0) }
            #expect(pids.count == 1)
            let pid = try #require(pids.last)
            #expect(kill(pid, 0) == 0)
            toggle.performClick(nil)
            save.performClick(nil)
            for _ in 0..<100 where kill(pid, 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
            #expect(kill(pid, 0) == -1 && errno == ESRCH)
        }
    }

    @Test func companionOmitsTheMeshAndDoesNotRunALegacyExecutable() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let observer = directory.appendingPathComponent("observer")
        try "#!/bin/sh\ntouch \"$0.ran\"\n".write(to: observer, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: observer.path)
        let source = WorkspaceSettingsStore.starter.replacingOccurrences(of: "enabled = false", with: "")
            .replacingOccurrences(of: "~/.local/bin/cotal", with: observer.path)
        let config = try WorkspaceConfig.load(Data(source.utf8))
        let app = NSApplication.shared
        let original = app.mainMenu
        let shell = TrialShell(windowTitle: "Companion test", prompt: "Pick a host", actions: [("Mac", .macAnchor)],
                               workspace: config)
        let launch = Notification(name: NSApplication.didFinishLaunchingNotification)
        shell.applicationDidFinishLaunching(launch)
        defer { shell.applicationWillTerminate(launch); app.mainMenu = original }
        let win = try #require(app.windows.first { $0.title == "Companion test" })
        defer { win.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(250))
        @MainActor func labels(_ view: NSView) -> [String] {
            [(view as? NSTextField)?.stringValue ?? ""] + view.subviews.flatMap(labels)
        }
        #expect(!FileManager.default.fileExists(atPath: observer.path + ".ran"))
        let content = try #require(win.contentView)
        #expect(!labels(content).contains { $0.contains("Cotal") })
    }

    @Test func changingLayoutsKeepsTheOriginalLiveViewsAndOneSelection() async throws {
        try await withWorkspace { window in
            let view = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            let control = window.titlebarAccessoryViewControllers.compactMap { $0.view as? NSSegmentedControl }.first
            let content = try #require(window.contentView)
            let grid = try #require(content.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            content.layoutSubtreeIfNeeded()
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            try #require(cards.count == 3)
            @MainActor func choose(_ name: String) {
                let index = view.indexOfItem(withTitle: name)
                #expect(index >= 0)
                if index >= 0 { view.performActionForItem(at: index) }
                grid.layoutSubtreeIfNeeded()
            }
            choose("Hero + Filmstrip")
            #expect(control?.selectedSegment == 1)
            #expect(cards[0].frame.height > grid.contentSize.height * 0.68)
            #expect(cards[0].frame.height < grid.contentSize.height * 0.81)
            #expect(cards[1].frame.height == cards[2].frame.height)
            #expect(cards[1].frame.height < cards[0].frame.height / 2)
            #expect(cards.allSatisfy { $0.window === window })
            choose("2-Up Split")
            #expect(control?.selectedSegment == 2)
            #expect(cards[0].frame.width == cards[1].frame.width)
            #expect(cards[0].frame.maxX < cards[1].frame.minX)
            #expect(cards[2].window == nil)
            choose("Grid")
            #expect(control?.selectedSegment == 0)
            #expect(cards.allSatisfy { $0.superview === grid.documentView })
        }
    }

    @Test func numberedCommandsSwapTheHeroAndKeepTheSelectionAcrossLayouts() async throws {
        try await withWorkspace { window in
            let menu = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            let numbers = menu.items.filter { $0.keyEquivalentModifierMask == .command }.compactMap { Int($0.keyEquivalent) }
            #expect(numbers == Array(1...9))
            let content = try #require(window.contentView)
            let grid = try #require(content.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            content.layoutSubtreeIfNeeded()
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            @MainActor func perform(_ title: String) {
                let index = menu.indexOfItem(withTitle: title)
                if index >= 0 { menu.performActionForItem(at: index) }
                grid.layoutSubtreeIfNeeded()
            }
            @MainActor func focus(_ n: Int) {
                let item = menu.items.first { $0.keyEquivalent == String(n) && $0.keyEquivalentModifierMask == .command }
                #expect(item != nil)
                if let item { menu.performActionForItem(at: menu.index(of: item)) }
                grid.layoutSubtreeIfNeeded()
            }
            perform("Hero + Filmstrip")
            focus(3)
            #expect(cards[2].frame.height > cards[0].frame.height)
            focus(2)
            #expect(cards[1].frame.height > cards[2].frame.height)
            perform("Overview / Zoom")
            #expect(cards[1].window === window && cards[0].window == nil)
            perform("2-Up Split")
            #expect(cards[1].frame.minX == 0 && cards[0].window === window)
            focus(3)
            #expect(cards[2].window === window && cards[2].frame.minX == 0)
            perform("Grid")
            #expect(cards.allSatisfy { $0.window === window })
        }
    }

    @Test func popOutAndCloseReturnTheSameDesktopToItsGrid() async throws {
        try await withWorkspace { window in
            let menu = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            let content = try #require(window.contentView)
            let grid = try #require(content.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Focus Desktop 2"))
            let item = menu.indexOfItem(withTitle: "Pop Out / Snap Back")
            let tools = window.titlebarAccessoryViewControllers.compactMap { $0.view as? NSButton }
            let button = tools.first { $0.accessibilityLabel() == "Pop Out / Snap Back" }
            #expect(button != nil)
            #expect(item >= 0)
            guard item >= 0 else { return }
            #expect(menu.items[item].keyEquivalent == "p")
            #expect(menu.items[item].keyEquivalentModifierMask == [.control, .command])
            for useClose in [true, false] {
                menu.performActionForItem(at: item)
                let detached = try #require(cards[1].window)
                try #require(detached !== window)
                #expect(detached.styleMask.contains(.resizable) && detached.isVisible)
                #expect(detached.title == cards[1].tile.label)
                #expect(cards[0].window === window && cards[2].window === window)
                detached.setContentSize(NSSize(width: 880, height: 580))
                detached.contentView?.layoutSubtreeIfNeeded()
                #expect(cards[1].frame.size == NSSize(width: 880, height: 580))
                if useClose { detached.close() } else { button?.performClick(nil) }
                #expect(!detached.isVisible)
                #expect(cards[1].superview === grid.documentView)
            }
        }
    }

    @Test func poppedDesktopOwnsItsResponderChainAndRestoresZoom() async throws {
        try await withWorkspace { window in
            let menu = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            let content = try #require(window.contentView)
            let grid = try #require(content.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Focus Desktop 1"))
            cards[0].zoomButton.performClick(nil)
            #expect(cards[2].window == nil)
            cards[0].popOutButton.performClick(nil)
            let other = try #require(cards[0].window)
            try #require(other !== window)
            defer { other.close() }
            #expect(cards[0].isDetached && cards[2].window === window)
            let host = try #require(other.contentView as? WorkspaceContentView)
            #expect(host.focusedGuest != nil && host.onPaste != nil)
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Focus Desktop 2"))
            #expect(window.firstResponder === content)
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Focus Desktop 1"))
            #expect(other.firstResponder === host)
            cards[0].popOutButton.performClick(nil)
            #expect(!cards[0].isDetached && cards[0].window === window)
        }
    }

    @Test func detachedInputIsScopedToTheWindowShowingThatSession() async throws {
        try await withWorkspace { window in
            let main = try #require(window.contentView as? WorkspaceContentView)
            let grid = try #require(main.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let session = try attachReady(cards[0], to: window)
            let shell = try #require(window.delegate as? NativeWorkspace)
            cards[0].popOutButton.performClick(nil)
            let other = try #require(cards[0].window)
            defer { other.close() }
            let host = try #require(other.contentView as? WorkspaceContentView)
            cards[0].focusButton.performClick(nil)
            #expect(main.focusedGuest?() == nil)
            #expect(host.focusedGuest?() == session.target)
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: other.windowNumber, context: nil, characters: "a",
                charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
            #expect(event.window === other)
            #expect(shell.keyboard(event))
            #expect(session.keys == ["0:down"])
            shell.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: other))
            #expect(session.keys == ["0:down", "0:up"])
            #expect(host.focusedGuest?() == nil)
            cards[1].zoomButton.performClick(nil)
            cards[0].focusButton.performClick(nil)
            #expect(cards[1].window === window)
            let oldFrame = other.frame
            cards[0].zoomButton.performClick(nil)
            for _ in 0..<50 where other.frame == oldFrame { try await Task.sleep(for: .milliseconds(20)) }
            #expect(other.frame != oldFrame)
            #expect(cards[2].window == nil && cards[1].window === window)
        }
    }

    @Test func savedWorkspaceRestoresOrderAndVisibilityAcrossEdits() async throws {
        var url: URL?
        try await withWorkspace(configure: { file in
            url = file
            let store = try WorkspaceSettingsStore(url: file)
            try store.saveWorkspace(name: "Compare", tiles: ["vm104", "vm100"])
            try store.saveArrangement(order: ["omarchy", "vm104", "vm100"], hidden: ["vm100"])
        }) { window in
            let file = try #require(url)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            @MainActor func order() -> [String] {
                root.layoutSubtreeIfNeeded()
                grid.layoutSubtreeIfNeeded()
                return (grid.documentView?.subviews.compactMap { $0 as? NativeTileCard } ?? [])
                    .sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }.map(\.tile.id)
            }
            #expect(order() == ["omarchy", "vm104"])
            let third = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.id == "omarchy" })
            let session = try attachReady(third, to: window)
            third.popOutButton.performClick(nil)
            let detached = try #require(third.window)
            defer { if detached !== window { detached.close() } }
            let compare = try #require(buttons("Compare", in: window).first)
            compare.performClick(nil)
            #expect(!detached.isVisible)
            #expect(session.disconnected)
            #expect(!third.selected)
            #expect(order() == ["vm104", "vm100"])
            let saved = try WorkspaceSettingsStore(url: file).config
            #expect(saved.hiddenTiles == ["omarchy"])
            #expect(saved.desktopOrder.prefix(2) == ["vm104", "vm100"])
            let zoom = try #require(buttons("Zoom", in: window).first { $0.identifier?.rawValue == "vm104" })
            zoom.performClick(nil)
            let remove = try #require(buttons("Remove", in: window).first { $0.identifier?.rawValue == "vm104" })
            remove.performClick(nil)
            #expect(order() == ["vm100"])
            #expect(try Set(WorkspaceSettingsStore(url: file).config.hiddenTiles) == ["omarchy", "vm104"])
            let restore = try #require(buttons("Add Back", in: window).first { $0.identifier?.rawValue == "vm104" })
            restore.performClick(nil)
            #expect(try WorkspaceSettingsStore(url: file).config.hiddenTiles == ["omarchy"])
            let all = try #require(buttons("All Hosts", in: window).first)
            all.performClick(nil)
            #expect(order() == ["vm104", "vm100", "omarchy"])
            #expect(try WorkspaceSettingsStore(url: file).config.hiddenTiles.isEmpty)
        }
    }

    @Test func saveAndDeleteTheCurrentVisibleWorkspace() async throws {
        var url: URL?
        try await withWorkspace(configure: { url = $0 }) { window in
            let file = try #require(url)
            let remove = try #require(buttons("Remove", in: window).first { $0.identifier?.rawValue == "vm104" })
            remove.performClick(nil)
            @MainActor func find<T: NSView>(_ view: NSView, matching: (T) -> Bool) -> T? {
                if let item = view as? T, matching(item) { return item }
                return view.subviews.compactMap { find($0, matching: matching) }.first
            }
            let root = try #require(window.contentView)
            let add: NSButton = try #require(find(root) { (button: NSButton) in button.toolTip == "Save Current Workspace" })
            add.performClick(nil)
            let sheet = try #require(window.attachedSheet)
            let form = try #require(sheet.contentView)
            let name = try #require(find(form) { (field: NSTextField) in field.isEditable })
            name.stringValue = "Office"
            let save = try #require(buttons("Save", in: sheet).first)
            save.performClick(nil)
            for _ in 0..<100 where buttons("Office", in: window).isEmpty {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(try WorkspaceSettingsStore(url: file).config.workspaces["Office"] == ["vm100", "omarchy"])
            let menu = try #require(buttons("Office", in: window).first?.menu)
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Delete Workspace"))
            #expect(try WorkspaceSettingsStore(url: file).config.workspaces.isEmpty)
            #expect(buttons("Office", in: window).isEmpty)
            #expect(buttons("Remove", in: window).count == 2)
        }
    }

    @Test func titleDragsAndInlineRenamesPersistWithoutReplacingSessions() async throws {
        var url: URL?
        try await withWorkspace(configure: { url = $0 }) { window in
            let file = try #require(url)
            let root = try #require(window.contentView)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let session = try attachReady(cards[1], to: window)
            cards[0].onReorder?(cards[1].tile.id)
            root.layoutSubtreeIfNeeded()
            grid.layoutSubtreeIfNeeded()
            #expect(cards[1].frame.origin == .zero)
            #expect(try WorkspaceSettingsStore(url: file).config.desktopOrder == ["vm104", "vm100", "omarchy"])
            cards[1].popOutButton.performClick(nil)
            defer { if cards[1].window !== window { cards[1].window?.close() } }
            let name = "Test lab • #2"
            cards[1].onRename?(name)
            #expect(cards[1].tile.label == name)
            #expect(cards[1].window?.title == name)
            #expect(!buttons(name, in: window).isEmpty)
            #expect(try WorkspaceSettingsStore(url: file).config.tiles.first { $0.id == "vm104" }?.label == name)
            #expect(!session.disconnected)
        }
    }

    @Test func statusGroupsFeedTheOfflineDrawerSidebarAndNumberedCommands() async throws {
        try await withWorkspace { window in
            let root = try #require(window.contentView as? WorkspaceContentView)
            let sidebar = try #require(root.subviews.compactMap { $0 as? WorkspaceSidebar }.first)
            let grid = try #require(root.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let waiting = try attachReady(cards[1], to: window)
            waiting.status = .connecting
            let active = try attachReady(cards[2], to: window)
            for _ in 0..<100 where sidebar.states["omarchy"] == nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            root.layoutSubtreeIfNeeded()
            grid.layoutSubtreeIfNeeded()
            #expect(cards[2].frame.origin == .zero)
            #expect(cards[1].frame.minY < cards[0].frame.minY)
            #expect(sidebar.states["vm104"] == "Connecting")
            #expect(sidebar.states["omarchy"] == "Connected")
            let host = try #require(buttons(cards[2].tile.label, in: window).first)
            host.performClick(nil)
            #expect(root.focusedGuest?() == active.target)
            let drawer = try #require(buttons("Offline (1)", in: window).first)
            drawer.performClick(nil)
            #expect(cards[0].window == nil && cards[1].window === window && cards[2].window === window)
            let menu = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Focus Desktop 1"))
            #expect(root.focusedGuest?() == active.target)
            active.status = .failed("Host unreachable")
            for _ in 0..<100 where sidebar.states["omarchy"] != nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(root.focusedGuest?() == nil)
            #expect(cards[2].window == nil && cards[1].window === window)
            #expect(drawer.title == "Offline (2)")
            drawer.performClick(nil)
            #expect(cards.allSatisfy { $0.window === window })
            cards[1].primary.performClick(nil)
            #expect(drawer.title == "Offline (3)")
            #expect(waiting.disconnected)
            #expect(buttons("Connect", in: window).contains { $0.identifier?.rawValue == "vm104" })
        }
    }

    @Test func sidebarConnectOpensSignInEvenWithOfflineCollapsed() async throws {
        try await withWorkspace { window in
            let drawer = try #require(buttons("Offline (3)", in: window).first)
            drawer.performClick(nil)
            #expect(buttons("Remove", in: window).isEmpty)
            let connect = try #require(buttons("Connect", in: window).first { $0.identifier?.rawValue == "vm104" })
            let shell = try #require(window.delegate as? NativeWorkspace)
            var presented = false
            shell.presentAlert = { alert in
                presented = alert.messageText.hasPrefix("Connect to ") && alert.accessoryView != nil
                return .alertSecondButtonReturn
            }
            connect.performClick(nil)
            #expect(presented)
            #expect(buttons("Remove", in: window).count == 3)
            #expect(!buttons("Connect", in: window).isEmpty)
        }
    }

    @Test func clickingLiveThumbnailsSwapsFocusWithoutSendingAGuestClick() async throws {
        try await withWorkspace { window in
            let content = try #require(window.contentView as? WorkspaceContentView)
            let menu = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
            let grid = try #require(content.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let first = try attachReady(cards[0], to: window)
            let second = try attachReady(cards[1], to: window)
            cards[0].focusButton.performClick(nil)
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Hero + Filmstrip"))
            let click = GuestPointerEvent.button(.left, down: true, at: GuestPixel(x: 1, y: 1))
            cards[1].video?.onPointer?(click)
            #expect(content.focusedGuest?() == first.target)
            #expect(second.pointers.isEmpty)
            try #require(cards[1].isThumbnail)
            cards[1].onSelectThumbnail?()
            #expect(content.focusedGuest?() == second.target)
            #expect(cards[0].isThumbnail && !cards[1].isThumbnail)
            #expect(second.pointers.isEmpty)
        }
    }

    @Test func rejectedRDPLoginOffersFreshSignIn() async throws {
        try await withWorkspace { window in
            let content = try #require(window.contentView)
            let grid = try #require(content.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let card = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard }
                .first { $0.tile.kind == .rdp })
            for code: UInt32 in [0x00020014, 0x0002001B] {
                card.showEnded(RDPDesktopSession.connectionFailure(code))
                #expect(card.needsRDPSignIn)
                #expect(card.primary.title == "Sign In…")
                #expect(card.status.stringValue == "RDP sign-in failed.")
            }
            card.showEnded(RDPDesktopSession.connectionFailure(0x00020006))
            #expect(!card.needsRDPSignIn)
            #expect(card.primary.title == "Reconnect")
        }
    }

    @Test func titlebarButtonHidesAndRestoresSidebar() async throws {
        try await withWorkspace { window in
            let content = try #require(window.contentView)
            let sidebar = try #require(content.subviews.compactMap { $0 as? WorkspaceSidebar }.first)
            let grid = try #require(content.subviews.compactMap { $0 as? NativeGuestGrid }.first)
            let toggle = try #require(window.titlebarAccessoryViewControllers.compactMap { $0.view as? NSButton }
                .first { $0.accessibilityLabel() == "Hide Sidebar" })
            window.setContentSize(CGSize(width: 760, height: 530))
            content.layoutSubtreeIfNeeded()
            grid.layoutSubtreeIfNeeded()
            let initial = grid.frame
            let cards = try #require(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard })
            let initialRightEdge = try #require(cards.map { $0.frame.maxX }.max())

            toggle.performClick(nil)
            content.layoutSubtreeIfNeeded()
            grid.layoutSubtreeIfNeeded()
            #expect(sidebar.isHidden)
            #expect(!toggle.isHiddenOrHasHiddenAncestor)
            #expect(toggle.accessibilityLabel() == "Show Sidebar")
            #expect(grid.frame.width >= initial.width + sidebar.frame.width)
            #expect(cards.contains { $0.frame.maxX > initialRightEdge })

            toggle.performClick(nil)
            content.layoutSubtreeIfNeeded()
            #expect(!sidebar.isHidden)
            #expect(toggle.accessibilityLabel() == "Hide Sidebar")
            #expect(grid.frame == initial)
            #expect(grid.documentView?.subviews.compactMap { $0 as? NativeTileCard } == cards)
        }
    }

    @Test func sidebarAndTemporaryTileRemoval() async throws {
        try await withWorkspace { window in
            for size in [CGSize(width: 1080, height: 720), CGSize(width: 760, height: 530)] {
                window.setContentSize(size)
                let content = try #require(window.contentView)
                content.layoutSubtreeIfNeeded()
                let scroll = try #require(content.subviews.compactMap { $0 as? NativeGuestGrid }.first)
                scroll.layoutSubtreeIfNeeded()
                let cards = try #require(scroll.documentView?.subviews.compactMap { $0 as? NativeTileCard })
                #expect(cards.count == 3)
                for card in cards {
                    card.layoutSubtreeIfNeeded()
                    #expect(card.frame.width >= 275)
                    #expect((card.video?.frame.height ?? 0) >= 64)
                }
            }
            #expect(buttons("Remove", in: window).count == 3)
            let remove = try #require(buttons("Remove", in: window).first)
            remove.performClick(nil)
            #expect(buttons("Remove", in: window).count == 2)
            let restore = try #require(buttons("Add Back", in: window).first)
            restore.performClick(nil)
            #expect(buttons("Remove", in: window).count == 3)
        }
    }

    @Test(.enabled(if: CGSessionCopyCurrentDictionary() != nil, "Minimizing requires a graphical login."),
          arguments: [false, true])
    func minimizeAndRestore(fullscreen: Bool) async throws {
        try await withWorkspace { window in
            @MainActor func waitFor(_ transition: String, _ condition: () -> Bool) async throws {
                for _ in 0..<100 {
                    if condition() { return }
                    try await Task.sleep(for: .milliseconds(60))
                }
                try #require(condition(), "Timed out waiting for \(transition)")
            }
            if fullscreen {
                let entry = FullScreenEntry(window)
                window.toggleFullScreen(nil)
                // macOS ignores a second transition until the entry animation ends.
                try await waitFor("full screen") { entry.finished }
                try await Task.sleep(for: .seconds(1))
                try #require(window.styleMask.contains(.fullScreen),
                             "macOS cancelled full-screen entry. Run in an unlocked graphical session.")
            }
            let before = buttons("Remove", in: window)
            let button = try #require(buttons("Return to Mac", in: window).first)
            button.performClick(nil)
            try await waitFor("minimize") { window.isMiniaturized }
            NSApp.unhide(nil)
            window.deminiaturize(nil)
            try await waitFor("restore") { !window.isMiniaturized && window.styleMask.contains(.fullScreen) == fullscreen }
            #expect(buttons("Remove", in: window) == before)
            if fullscreen { window.toggleFullScreen(nil) }
        }
    }
}
#endif
