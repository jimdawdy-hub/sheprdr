#if canImport(CSheprdrRDP)
import AppKit
import Security

protocol ScreenLockNotifications: AnyObject {
    func addObserver(_ observer: Any, selector: Selector, name: Notification.Name?, object: String?,
                     suspensionBehavior: DistributedNotificationCenter.SuspensionBehavior)
    func removeObserver(_ observer: Any)
}

extension DistributedNotificationCenter: ScreenLockNotifications {}

@MainActor
final class NativeWorkspace: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let store: WorkspaceSettingsStore
    private let defaults: UserDefaults
    let microphone: MicrophoneSharing
    let camera: CameraSharing
    private lazy var mediaBanner = makeMediaBanner()
    private var mediaHeight: NSLayoutConstraint!
    private let mediaNotice = NSStackView()
    private var mediaNoticeHeight: NSLayoutConstraint!
    private var config: WorkspaceConfig
    private let grid = NativeGuestGrid()
    private lazy var offlineBar = NSButton(title: "Offline", target: self, action: #selector(toggleOffline))
    private var offlineCollapsed = false
    private var layoutMode = GuestGridLayout.Mode.grid
    private lazy var layoutControl = NSSegmentedControl(labels: GuestGridLayout.Mode.allCases.map(\.rawValue),
        trackingMode: .selectOne, target: self, action: #selector(changeLayout(_:)))
    private let sidebar = WorkspaceSidebar()
    private let divider = NSBox()
    private let sidebarToggle = NSButton()
    private var gridLeading: NSLayoutConstraint?
    private let empty = NSTextField(labelWithString: "Add a VM to open a desktop.")
    private var removed = Set<String>()
    private var connectionProfiles: [String: WorkspaceConfig.Tile] = [:]
    var hostOperations = HostOperations()
    private var hostActions: [String: TileHostActions] = [:]
    private var minimizeAfterFullscreen = false
    private var restoreFullscreen = false
    private lazy var settings: WorkspaceSettingsController = {
        let controller = WorkspaceSettingsController(store: store) { [weak self] config in
            self?.applySettings(config)
        }
        controller.microphone = microphone
        controller.camera = camera
        controller.savePassword = { [weak self] password, tile, user in
            guard let self else { return errSecNotAvailable }
            let result = savePassword(password, tile, user)
            if result == errSecSuccess, let card = card(tile.id), card.needsRDPSignIn,
               card.tile.hasSameRDPLogin(as: tile) {
                card.showEnded(.disconnected)
            }
            return result
        }
        return controller
    }()
    private var router: NativeInputRouter
    private var skippedMediaShortcuts: [MediaCommand] = []
    private var broadcast: [DesktopInputTarget] = []
    private lazy var banner = NSButton(title: "", target: self, action: #selector(clearInput))
    private var bannerHeight: NSLayoutConstraint!
    private lazy var palette = CommandPalette()
    private var cards: [NativeTileCard] = []
    private var sessions: [String: any NativeDesktopSession] = [:]
    private var connecting: [String: Task<Void, Never>] = [:]
    private struct Recovery {
        let profile: WorkspaceConfig.Tile
        let restart: @MainActor () -> Void
        var schedule = ReconnectSchedule()
    }
    private var recovery: [String: Recovery] = [:]
    private var selected: String?
    private var zoomed: String?
    private var splitPins: [String] = []
    private var splitPair: [String] = []
    private var generation: UInt64 = 0
    private var window: NSWindow?
    var makeWindow = NSWindow.init(contentRect:styleMask:backing:defer:)
    private var detached: [String: NSWindow] = [:]
    private(set) var frames: Timer?
    private var presentation: [String: DesktopPresentation] = [:]
    private var unmuted = Set<String>()
    var notifications = DesktopNotifications()
    var activateApplication: () -> Void = { NSApp.activate() }
    var uptime: () -> TimeInterval = { TimeInterval(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 }
    private var nextFrameSample: TimeInterval? =
        ProcessInfo.processInfo.environment["SHEPRDR_FRAME_STATS"] == "1" ? 0 : nil
    private var frameSampling: Task<Void, Never>?
    private var keyboardMonitor: Any?
    private var workspaceObservers: [NSObjectProtocol] = []
    var workspaceEvents = NSWorkspace.shared.notificationCenter
    var screenEvents: any ScreenLockNotifications = DistributedNotificationCenter.default()
    var network = WorkspaceNetwork()
    var recoveryProbe: (String, UInt16) async -> Bool = { host, port in
        await ConnectionProbe.tcp(host: host, port: port) == .open
    }
    private var asleep = false
    private var online = true
    private let mesh = WorkspaceMesh()
    private var terminating = false
    private var clipboard: NativeClipboardController?
    let pasteboard: NSPasteboard
    private lazy var rdpClipboard = RDPClipboardController(pasteboard: pasteboard)
    private var nextClipboardPoll: TimeInterval = 0
    private var pendingPastes: [String: Task<Void, Never>] = [:]
    private var screenshot: Task<Void, Never>?

    init(store: WorkspaceSettingsStore, defaults: UserDefaults = .standard, pasteboard: NSPasteboard = .general) throws {
        self.pasteboard = pasteboard
        self.store = store
        self.defaults = defaults
        self.microphone = MicrophoneSharing(input: MacMicrophone(), defaults: defaults)
        self.camera = CameraSharing(input: MacCamera(), defaults: defaults)
        let config = store.config
        guard let zoom = NativeKeyboard.shortcut(from: config.window.zoomHotkey),
              let mac = NativeKeyboard.shortcut(from: config.window.macHotkey) else {
            throw CompanionLaunchError.invalidConfig
        }
        self.config = config
        self.router = NativeInputRouter(zoom: zoom, mac: mac, numberShortcuts: config.window.numberShortcuts)
        super.init()
        microphone.onChange = { [weak self] in self?.updateMedia() }
        microphone.onProblem = { [weak self] problem in self?.microphoneProblem(problem) }
        camera.onChange = { [weak self] in self?.updateMedia() }
        camera.onProblem = { [weak self] problem in self?.cameraProblem(problem) }
    }

    private func desktopWindow(width: CGFloat, height: CGFloat) -> NSWindow {
        makeWindow(NSRect(x: 0, y: 0, width: width, height: height),
                   [.titled, .closable, .miniaturizable, .resizable], .buffered, false)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = desktopWindow(width: 1080, height: 720)
        window.title = "Sheprdr"
        window.minSize = CGSize(width: 760, height: 530)
        window.delegate = self
        window.acceptsMouseMovedEvents = true
        self.window = window

        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        let content = workspaceContent()
        window.contentView = content
        divider.boxType = .separator
        offlineBar.bezelStyle = .accessoryBarAction
        offlineBar.imagePosition = .imageLeading
        offlineBar.alignment = .left
        banner.isHidden = true
        banner.isBordered = false
        banner.wantsLayer = true
        banner.layer?.backgroundColor = NSColor(srgbRed: 0.75, green: 0.04, blue: 0.16, alpha: 1).cgColor
        banner.contentTintColor = .white
        banner.font = .boldSystemFont(ofSize: 13)
        bannerHeight = banner.heightAnchor.constraint(equalToConstant: 0)
        mediaHeight = mediaBanner.heightAnchor.constraint(equalToConstant: 0)
        mediaNotice.isHidden = true
        mediaNotice.alignment = .centerY
        mediaNoticeHeight = mediaNotice.heightAnchor.constraint(equalToConstant: 0)
        for view in [sidebar, divider, grid, empty, offlineBar, banner, mediaNotice, mediaBanner] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            banner.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            banner.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            banner.topAnchor.constraint(equalTo: content.topAnchor),
            bannerHeight,
            mediaNotice.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            mediaNotice.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            mediaNotice.topAnchor.constraint(equalTo: banner.bottomAnchor),
            mediaNoticeHeight,
            mediaBanner.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            mediaBanner.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            mediaBanner.topAnchor.constraint(equalTo: mediaNotice.bottomAnchor),
            mediaHeight,
            sidebar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: mediaBanner.bottomAnchor),
            sidebar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 224),
            divider.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            divider.topAnchor.constraint(equalTo: mediaBanner.bottomAnchor),
            divider.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            grid.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8),
            grid.topAnchor.constraint(equalTo: mediaBanner.bottomAnchor, constant: 8),
            grid.bottomAnchor.constraint(equalTo: offlineBar.topAnchor, constant: -4),
            offlineBar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -4),
            offlineBar.leadingAnchor.constraint(equalTo: grid.leadingAnchor),
            offlineBar.trailingAnchor.constraint(equalTo: grid.trailingAnchor),
            empty.centerXAnchor.constraint(equalTo: grid.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: grid.centerYAnchor)
        ])
        sidebarToggle.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: nil)
        sidebarToggle.imagePosition = .imageOnly
        sidebarToggle.bezelStyle = .accessoryBarAction
        sidebarToggle.frame.size = NSSize(width: 34, height: 24)
        sidebarToggle.target = self
        sidebarToggle.action = #selector(toggleSidebar)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .leading
        accessory.view = sidebarToggle
        window.addTitlebarAccessoryViewController(accessory)
        let layouts = NSTitlebarAccessoryViewController()
        layouts.layoutAttribute = .trailing
        layoutControl.sizeToFit()
        layoutControl.selectedSegment = 0
        layouts.view = layoutControl
        window.addTitlebarAccessoryViewController(layouts)
        let popOut = NSButton(image: NSImage(systemSymbolName: "macwindow.on.rectangle", accessibilityDescription: nil)!,
                              target: self, action: #selector(popOutSelection))
        popOut.setAccessibilityLabel("Pop Out / Snap Back")
        popOut.toolTip = "Pop Out / Snap Back"
        popOut.bezelStyle = .accessoryBarAction
        popOut.frame.size = NSSize(width: 34, height: 24)
        let detach = NSTitlebarAccessoryViewController()
        detach.layoutAttribute = .trailing
        detach.view = popOut
        window.addTitlebarAccessoryViewController(detach)
        updateSidebarLayout()
        sidebar.onBeginAddressEditing = { [weak self] in self?.clearInput() }
        sidebar.onInspectMesh = { [weak self] in self?.mesh.inspect(relativeTo: $0) }
        sidebar.onHost = { [weak self] id in
            guard let self, let card = card(id) else { return }
            select(id)
            if sessions[id] == nil && connecting[id] == nil { connectCard(card.primary) }
        }
        sidebar.onOpenWorkspace = { [weak self] in self?.openWorkspace($0) }
        sidebar.onSaveWorkspace = { [weak self] in self?.saveWorkspace() }
        sidebar.onDeleteWorkspace = { [weak self] in self?.updateWorkspace($0, members: nil) }
        sidebar.wireAddress(target: self, action: #selector(addVM))
        sidebar.returnToMac.target = self
        sidebar.returnToMac.action = #selector(returnToMac)
        sidebar.settings.target = self
        sidebar.settings.action = #selector(showSettings)
        installMenus()
        reconcileCards()
        monitorInput()
        notifications.onOpen = { [weak self] id, generation in
            guard let self, let session = sessions[id], session.target.generation == generation,
                  session.status == .ready else { return }
            NSApp.unhide(nil)
            (detached[id] ?? self.window)?.deminiaturize(nil)
            select(id)
            activateApplication()
        }
        mesh.onChange = { [weak self] in self?.renderRoster() }
        mesh.configure(config.cotal)
        rdpClipboard.onStatus = { [weak self] id, state in self?.card(id)?.updateClipboard(state: state) }
        configureClipboard()
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        restoreMediaShortcuts()
        if WorkspaceFirstUse.shouldOpenSetup(at: store.url, hasGuests: !cards.isEmpty, defaults: defaults) {
            showSettings()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func workspaceContent() -> WorkspaceContentView {
        let content = WorkspaceContentView()
        content.focusedGuest = { [weak self, weak content] in
            guard let self, config.clipboard.mode != "none", let target = router.target, let owner = content?.window,
                  card(target.id)?.window === owner else { return nil }
            return target
        }
        content.onPaste = { [weak self] in self?.pasteToGuest($0, terminal: false) }
        return content
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard !terminating else { return }
        terminating = true
        stopAllMedia()
        for actions in hostActions.values { actions.stop() }
        hostOperations.stop()
        releaseInput()
        clipboard?.stop()
        frames?.invalidate()
        frameSampling?.cancel()
        mesh.stop()
        network.stop()
        for connection in connecting.values { connection.cancel() }
        recovery.removeAll()
        if let keyboardMonitor { NSEvent.removeMonitor(keyboardMonitor) }
        screenEvents.removeObserver(self)
        for observer in workspaceObservers { workspaceEvents.removeObserver(observer) }
        for (id, connection) in sessions {
            stopAudio(id)
            connection.disconnect()
        }
        rdpClipboard.stop()
    }

    func applicationDidBecomeActive(_ notification: Notification) { sidebar.refreshIdentity() }
    func applicationDidHide(_ notification: Notification) {
        microphone.stopTest()
        camera.stopPreview()
    }
    func windowDidResignKey(_ notification: Notification) { clearInput() }
    func windowWillMiniaturize(_ notification: Notification) { clearInput() }
    func applicationDidResignActive(_ notification: Notification) {
        clearInput()
        microphone.focusChanged(to: nil)
        camera.focusChanged(to: nil)
    }

    @objc private func toggleSidebar() {
        if !sidebar.isHidden, let responder = window?.firstResponder as? NSView, responder.isDescendant(of: sidebar) {
            window?.makeFirstResponder(nil)
        }
        sidebar.isHidden.toggle()
        updateSidebarLayout()
    }

    private func updateSidebarLayout() {
        guard let content = window?.contentView else { return }
        divider.isHidden = sidebar.isHidden
        gridLeading?.isActive = false
        let leading = sidebar.isHidden ? content.leadingAnchor : divider.trailingAnchor
        gridLeading = grid.leadingAnchor.constraint(equalTo: leading, constant: 8)
        gridLeading?.isActive = true
        let label = sidebar.isHidden ? "Show Sidebar" : "Hide Sidebar"
        sidebarToggle.toolTip = label
        sidebarToggle.setAccessibilityLabel(label)
    }

    private func reconcileCards() {
        let existing = Dictionary(uniqueKeysWithValues: cards.map { ($0.tile.id, $0) })
        let order = Dictionary(uniqueKeysWithValues: zip(config.desktopOrder, config.desktopOrder.indices))
        let guests = config.tiles.filter { $0.kind != .macAnchor }.sorted {
            order[$0.id, default: .max] < order[$1.id, default: .max]
        }
        let ids = Set(guests.map(\.id))
        removed = Set(config.hiddenTiles)
        let visible = ids.subtracting(removed)
        for id in existing.keys where !visible.contains(id) {
            detached[id]?.close()
            disconnect(id, refreshClipboard: false)
            hostActions.removeValue(forKey: id)?.stop()
        }
        if let selected, !visible.contains(selected) { self.selected = nil }
        if let zoomed, !visible.contains(zoomed) { self.zoomed = nil }
        cards = guests.map { tile in
            let card = existing[tile.id] ?? NativeTileCard(tile: tile)
            if connecting[tile.id] != nil, recovery[tile.id] != nil, !canRecover(tile) {
                if sessions[tile.id] != nil {
                    connecting.removeValue(forKey: tile.id)?.cancel()
                } else if connectionProfiles[tile.id] == nil {
                    disconnect(tile.id)
                }
            }
            let old = connectionProfiles[tile.id]
            if microphone.owner == tile.id && !matchesConnectedDesktop(tile) { microphone.stop() }
            if camera.owner == tile.id && !matchesConnectedDesktop(tile) { camera.stop() }
            let pending = old.map { WorkspaceProfile(tile: $0).fields.filter { $0.key != "label" } !=
                WorkspaceProfile(tile: tile).fields.filter { $0.key != "label" } } ?? false
            card.updateProfile(tile, pendingReconnect: pending)
            card.oneWayClipboard = config.clipboard.mode == "mac_to_guest"
            detached[tile.id]?.title = tile.label
            card.onRename = { [weak self] label in
                guard let self else { return }
                var profile = WorkspaceProfile(tile: tile)
                profile.label = label
                do { applySettings(try store.save(profile: profile)) }
                catch { NSAlert(error: error).runModal() }
            }
            card.onReorder = { [weak self] source in
                guard let self else { return }
                var ids = cards.map(\.tile.id)
                guard let from = ids.firstIndex(of: source), let to = ids.firstIndex(of: tile.id) else { return }
                ids.remove(at: from)
                ids.insert(source, at: to)
                arrange(order: ids, hidden: removed)
            }
            for (button, action) in [(card.primary, #selector(connectCard(_:))), (card.trustButton, #selector(trustDesktop(_:))),
                                     (card.focusButton, #selector(selectCard(_:))),
                                     (card.speakerButton, #selector(toggleAudio(_:))),
                                     (card.microphoneButton, #selector(toggleMicrophone(_:))),
                                     (card.cameraButton, #selector(toggleCamera(_:))),
                                     (card.zoomButton, #selector(zoomCard(_:))),
                                     (card.popOutButton, #selector(popOutCard(_:))),
                                     (card.doctorButton, #selector(diagnose(_:))),
                                     (card.removeButton, #selector(removeCard(_:))), (card.sendClipboard, #selector(sendClipboard(_:)))] {
                button.target = self
                button.action = action
                button.identifier = NSUserInterfaceItemIdentifier(tile.id)
            }
            card.video?.onPointer = { [weak self] event in self?.point(at: tile.id, event: event) }
            card.onEditProfile = { [weak self] in self?.editProfile(tile.id) }
            if visible.contains(tile.id) { configureHostActions(card, connectedProfile: old) }
            card.onSelectThumbnail = { [weak self] in self?.select(tile.id) }
            card.makeMenu = { [weak self] in self?.tileMenu(tile.id) ?? NSMenu() }
            return card
        }
        layoutGrid()
        renderRoster()
    }

    private func applySettings(_ updated: WorkspaceConfig) {
        releaseInput()
        if updated.window.followFocusAudio != config.window.followFocusAudio {
            for id in unmuted { stopAudio(id) }
        }
        config = updated
        if let zoom = NativeKeyboard.shortcut(from: updated.window.zoomHotkey),
           let mac = NativeKeyboard.shortcut(from: updated.window.macHotkey) {
            router = NativeInputRouter(zoom: zoom, mac: mac, numberShortcuts: updated.window.numberShortcuts)
            restoreMediaShortcuts()
        }
        mesh.configure(updated.cotal)
        installMenus()
        reconcileCards()
        configureClipboard()
    }

    // During a broadcast, only explicit pastes can cross the clipboard boundary.
    private var clipboardSessions: [String: any NativeDesktopSession] {
        !terminating && broadcast.isEmpty ? sessions : [:]
    }

    private func updateClipboardScope() {
        var current = clipboardSessions
        for card in cards where current[card.tile.id] != nil && !matchesConnectedDesktop(card.tile) {
            current.removeValue(forKey: card.tile.id)
        }
        rdpClipboard.update(sessions: current, focus: router.target, config: config.clipboard)
        clipboard?.setFocus(router.target?.id)
    }

    private func configureClipboard() {
        for card in cards { card.clipboardDisabled = !broadcast.isEmpty || config.clipboard.mode == "none" }
        updateClipboardScope()
        let active = cards.compactMap { card -> WorkspaceConfig.Tile? in
            let tile = card.tile
            guard clipboardSessions[tile.id]?.status == .ready, matchesConnectedDesktop(tile),
                  let live = connectionProfiles[tile.id], live.sshTarget == tile.sshTarget,
                  live.clipboardSession == tile.clipboardSession,
                  live.effectiveSessionType == tile.effectiveSessionType else { return nil }
            return live
        }
        let next = NativeClipboardController(config: config, profiles: active) { [weak self] status in
            guard let id = status.target else { return }
            self?.card(id)?.updateClipboard(state: status.state)
        }
        if clipboard?.arguments == next?.arguments { return }
        clipboard?.stop()
        for card in cards where card.tile.kind == .moonlight { card.updateClipboard(state: "unavailable") }
        clipboard = next
        clipboard?.start()
        clipboard?.setFocus(router.target?.id)
    }

    @objc private func changeLayout(_ sender: AnyObject) {
        let index = (sender as? NSMenuItem)?.tag ?? layoutControl.selectedSegment
        changeLayout(index: index)
    }

    private func changeLayout(index: Int) {
        guard GuestGridLayout.Mode.allCases.indices.contains(index) else { return }
        layoutMode = GuestGridLayout.Mode.allCases[index]
        layoutControl.selectedSegment = index
        zoomed = nil
        layoutGrid()
    }

    @objc private func zoomCard(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        select(id)
        toggleZoom()
    }

    @objc private func popOutCard(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        selected = id
        popOut(id)
    }

    private var displayedSelection: String? {
        if let selected, detached[selected] != nil { return selected }
        grid.layoutSubtreeIfNeeded()
        let displayed = orderedCards.compactMap { card -> String? in
            guard card.window === window, let video = card.video,
                  !video.visibleRect.intersection(video.bounds).isEmpty else { return nil }
            return card.tile.id
        }
        if let selected, displayed.contains(selected) { return selected }
        return splitPair.first(where: displayed.contains) ?? displayed.first
    }

    @objc private func popOutSelection() {
        guard let id = displayedSelection else { return }
        popOut(id)
    }

    private func popOut(_ id: String) {
        guard let card = card(id) else { return }
        if let other = detached[id] {
            other.close()
            return
        }
        clearInput()
        zoomed = nil
        let other = desktopWindow(width: 960, height: 620)
        other.title = card.tile.label
        other.isReleasedWhenClosed = false
        other.delegate = self
        other.minSize = NSSize(width: 320, height: 220)
        detached[id] = other
        card.isDetached = true
        layoutGrid()
        let content = workspaceContent()
        other.contentView = content
        card.frame = content.bounds
        card.autoresizingMask = [.width, .height]
        content.addSubview(card)
        let indicator = makeMediaBanner()
        indicator.autoresizingMask = [.width, .minYMargin]
        content.mediaBanner = indicator
        content.addSubview(indicator)
        updateMedia()
        other.center()
        other.makeKeyAndOrderFront(nil)
        select(id)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow,
              let id = detached.first(where: { $0.value === closing })?.key else { return }
        if router.target?.id == id { clearInput() }
        detached[id] = nil
        card(id)?.isDetached = false
        card(id)?.autoresizingMask = []
        card(id)?.removeFromSuperview()
        closing.contentView = nil
        layoutGrid()
    }

    @objc private func focusNumber(_ item: NSMenuItem) {
        focusDesktop(at: item.tag)
    }

    private func focusDesktop(at index: Int) {
        let visible = orderedCards
        guard visible.indices.contains(index) else { return }
        select(visible[index].tile.id)
    }

    private static let numberPreference = "Use ⌘1–9 to Focus Desktops"

    @objc private func toggleNumbers() {
        let keys = config.window
        do {
            applySettings(try store.save(zoomHotkey: keys.zoomHotkey.displayString, macHotkey: keys.macHotkey.displayString,
                                         numberShortcuts: !keys.numberShortcuts))
        } catch { NSAlert(error: error).runModal() }
    }

    @objc private func toggleReconnect() {
        do { applySettings(try store.saveAutoReconnect(config.window.autoReconnect == false)) }
        catch { NSAlert(error: error).runModal() }
    }

    @objc private func toggleFollowAudio() {
        let focused = router.target
        do {
            applySettings(try store.saveFollowFocusAudio(config.window.followFocusAudio != true))
            if let focused, sessions[focused.id]?.target == focused { select(focused.id) }
        } catch { NSAlert(error: error).runModal() }
    }

    @objc private func toggleOffline() {
        offlineCollapsed.toggle()
        layoutGrid()
    }

    private func updateState(_ id: String, _ status: NativeDesktopStatus) {
        let state: String?
        switch status {
        case .ready: state = "Connected"
        case .connecting, .needsCertificateTrust: state = "Connecting"
        default: state = nil
        }
        guard sidebar.states[id] != state else { return }
        if status == .ready { recovery[id]?.schedule.connected() }
        sidebar.states[id] = state
        if status == .ready && connectionProfiles[id]?.kind == .moonlight { configureClipboard() }
        layoutGrid()
        renderRoster()
    }

    private var orderedCards: [NativeTileCard] {
        func rank(_ card: NativeTileCard) -> Int {
            guard let state = sidebar.states[card.tile.id] else { return 2 }
            return state == "Connected" ? 0 : 1
        }
        return cards.filter {
            !removed.contains($0.tile.id) && (!offlineCollapsed || rank($0) < 2 || detached[$0.tile.id] != nil)
        }.sorted { rank($0) < rank($1) }
    }

    private func layoutGrid() {
        let count = cards.filter {
            !removed.contains($0.tile.id) && detached[$0.tile.id] == nil && sidebar.states[$0.tile.id] == nil
        }.count
        offlineBar.isHidden = count == 0
        offlineBar.title = "Offline (\(count))"
        offlineBar.image = NSImage(systemSymbolName: offlineCollapsed ? "chevron.right" : "chevron.down",
                                   accessibilityDescription: nil)
        var visible = orderedCards.filter { detached[$0.tile.id] == nil }
        if let zoomed, let card = visible.first(where: { $0.tile.id == zoomed }) {
            visible = [card]
        } else { zoomed = nil }
        if layoutMode != .grid, let index = visible.firstIndex(where: { $0.tile.id == selected }) {
            let active = visible.remove(at: index)
            visible.insert(active, at: 0)
        }
        if layoutMode != .split {
            splitPair.removeAll()
        } else if zoomed == nil {
            let keepPair = selected.map(splitPair.contains) ?? true
            let priority = splitPins + (keepPair ? splitPair : [])
            for id in priority.reversed() {
                guard let index = visible.firstIndex(where: { $0.tile.id == id }) else { continue }
                let pane = visible.remove(at: index)
                visible.insert(pane, at: 0)
            }
            visible = Array(visible.prefix(2))
            splitPair = visible.map(\.tile.id)
        }
        grid.show(visible, mode: layoutMode)
        if let target = router.target, card(target.id)?.window == nil || !broadcastIsCurrent { clearInput() }
        empty.isHidden = !visible.isEmpty
        if visible.isEmpty {
            if count > 0 && offlineCollapsed { empty.stringValue = "Expand Offline below to see your desktops." }
            else if !detached.isEmpty { empty.stringValue = "Close a pop-out window to return its desktop here." }
            else { empty.stringValue = cards.isEmpty ? "Add a VM to open a desktop." : "Use Add Back to restore a desktop." }
        }
    }

    private func card(_ id: String) -> NativeTileCard? { cards.first { $0.tile.id == id } }

    private func tileMenu(_ id: String) -> NSMenu {
        let menu = NSMenu()
        func item(_ title: String, _ action: Selector) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = id
        }
        if sessions[id]?.status == .ready {
            item("Copy Screenshot", #selector(copyTile(_:)))
            let choices = NSMenu(title: "Watchdog")
            for (index, choice) in Self.watches.enumerated() {
                let action = choices.addItem(withTitle: choice.title, action: #selector(watchTile(_:)), keyEquivalent: "")
                action.tag = index
                action.target = self
                action.representedObject = id
                action.state = presentation[id]?.watchdog.mode == choice.mode ? .on : .off
            }
            menu.addItem(withTitle: choices.title, action: nil, keyEquivalent: "").submenu = choices
        }
        if card(id)?.tile.kind == .rdp {
            item(MediaCommand.select.rawValue + "…", #selector(selectMicrophone(_:)))
            item(MediaCommand.selectCamera.rawValue + "…", #selector(selectCamera(_:)))
        }
        item("Connection Doctor", #selector(diagnose(_:)))
        item("Edit Profile", #selector(editTile(_:)))
        let title = splitPins.contains(id) ? "Unpin from Split" : "Pin for Split"
        item(title, #selector(toggleSplitPin(_:)))
        if let assign = mesh.assignmentMenu(for: id, assign: { [weak self] agent, target in
            guard let self else { return }
            do { applySettings(try store.assign(agent: agent, to: target)) }
            catch { NSAlert(error: error).runModal() }
        }) { menu.addItem(assign) }
        hostActions[id]?.append(to: menu)
        menu.addItem(.separator())
        item("Disconnect", #selector(disconnectTile(_:)))
        item("Remove", #selector(removeTile(_:)))
        return menu
    }

    private static let watches: [(title: String, mode: DesktopWatchdog.Mode)] = [
        ("Off", .off), ("Notify when idle (30s)", .idle), ("Notify on screen change", .change)
    ]

    @objc private func watchTile(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, Self.watches.indices.contains(sender.tag) else { return }
        armWatch(id, mode: Self.watches[sender.tag].mode)
    }

    private func armWatch(_ id: String, mode: DesktopWatchdog.Mode) {
        guard let session = sessions[id], session.status == .ready else { return }
        presentation[id]?.watchdog.arm(mode, now: uptime(), lastDamageTime: session.lastDamageTime,
                                       visualFingerprint: card(id)?.video?.visualFingerprint())
        if mode != .off { notifications.requestPermission() }
    }

    @objc private func copyTile(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { copyScreenshot(id) }
    }

    private func copyScreenshot(_ id: String) {
        guard let card = card(id), let view = card.video,
              let session = sessions[id], session.status == .ready else { return }
        screenshot?.cancel()
        let change = pasteboard.changeCount
        screenshot = Task { [weak self, pasteboard] in
            guard !Task.isCancelled, pasteboard.changeCount == change else { return }
            let copied = await DesktopScreenshot.copy(session, from: view, to: pasteboard) {
                self?.sessions[id] === session
            }
            guard !Task.isCancelled, self?.sessions[id] === session else { return }
            card.showToast(copied ? "Screenshot copied" : "Screenshot unavailable")
        }
    }

    @objc private func editTile(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        editProfile(id)
    }

    private func editProfile(_ id: String) {
        clearInput()
        settings.showVMSetup(profileID: id)
    }

    @objc private func diagnose(_ sender: AnyObject) {
        guard let id = (sender as? NSButton)?.identifier?.rawValue ?? (sender as? NSMenuItem)?.representedObject as? String,
              let card = card(id) else { return }
        clearInput()
        let tile = card.tile
        var reason = card.status.stringValue
        if tile.kind == .rdp {
            reason += "\n" + microphone.diagnostics(for: sessions[id]?.microphone)
            reason += "\n" + camera.diagnostics(for: sessions[id]?.camera)
        }
        ConnectionDoctor.show(for: tile, reason: reason, relativeTo: (sender as? NSButton) ?? card,
            retry: { [weak self, weak card] in
                guard let self, let card else { return }
                disconnect(id)
                connectCard(card.primary)
            }, edit: { [weak self] in self?.editProfile(id) },
            forgetCertificate: { [weak self] in self?.confirmForget(tile) })
    }

    private func confirmForget(_ tile: WorkspaceConfig.Tile) {
        guard let owner = card(tile.id)?.window, let pin = tile.certificateSHA256 else { return }
        let alert = NSAlert()
        alert.messageText = "Forget the certificate for \(tile.label)?"
        alert.informativeText = "Verify the change with the administrator of \(tile.host ?? tile.label) before resetting trust. The saved SHA-256 fingerprint is \(pin)."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Forget Certificate").hasDestructiveAction = true
        alert.beginSheetModal(for: owner) { [weak self] result in
            guard result == .alertSecondButtonReturn, let self else { return }
            do { applySettings(try store.forgetRDPCertificate(for: tile)) }
            catch { NSAlert(error: error).runModal() }
        }
    }

    @objc private func disconnectTile(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { disconnect(id) }
    }

    @objc private func removeTile(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let card = card(id) else { return }
        removeCard(card.removeButton)
    }

    @objc private func toggleSplitPin(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        if splitPins.contains(id) {
            splitPins.removeAll { $0 == id }
        } else {
            splitPins = Array((splitPins + [id]).suffix(2))
        }
        layoutGrid()
    }

    private func arrange(order: [String], hidden: Set<String>) {
        do { applySettings(try store.saveArrangement(order: order, hidden: order.filter(hidden.contains))) }
        catch { NSAlert(error: error).runModal() }
    }

    private func openWorkspace(_ name: String?) {
        let ids = cards.map(\.tile.id)
        let members = name.flatMap { config.workspaces[$0] } ?? ids
        let hidden = Set(ids).subtracting(members)
        arrange(order: members + ids.filter(hidden.contains), hidden: hidden)
    }

    private func saveWorkspace() {
        guard let window else { return }
        clearInput()
        let members = cards.map(\.tile.id).filter { !removed.contains($0) }
        let name = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        name.placeholderString = "Workspace name"
        let alert = NSAlert()
        alert.messageText = "Save Current Workspace"
        alert.informativeText = "Save \(members.count) desktops in their current order. Enter an existing name to replace it."
        alert.accessoryView = name
        alert.window.initialFirstResponder = name
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.updateWorkspace(name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), members: members)
        }
    }

    private func updateWorkspace(_ name: String, members: [String]?) {
        do { applySettings(try store.saveWorkspace(name: name, tiles: members)) }
        catch { NSAlert(error: error).runModal() }
    }

    @objc private func removeCard(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        arrange(order: cards.map(\.tile.id), hidden: removed.union([id]))
    }

    @objc private func addBack(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        arrange(order: cards.map(\.tile.id), hidden: removed.subtracting([id]))
    }

    @objc private func toggleZoom() {
        if let selected, let other = detached[selected] { other.zoom(nil); return }
        zoomed = zoomed == nil ? displayedSelection : nil
        layoutGrid()
    }

    @objc private func showPalette() {
        guard let owner = selected.flatMap({ detached[$0] }) ?? window else { return }
        let original = router.target
        clearInput()
        palette.show(commands: paletteCommands(), relativeTo: owner) { [weak self] _ in
            guard let self, !palette.dismissedByFocusLoss, let original, sessions[original.id]?.target == original else { return }
            select(original.id)
        }
    }

    private func paletteCommands() -> [PaletteCommand] {
        var commands: [PaletteCommand] = []
        func add(_ title: String, _ detail: String, _ run: @escaping @MainActor (NativeWorkspace) -> Void) {
            commands.append(PaletteCommand(title: title, detail: detail) { [weak self] in
                if let self { run(self) }
            })
        }
        for card in cards {
            let tile = card.tile
            add(tile.label, tile.host ?? tile.id) { $0.selectCard(card.primary) }
        }
        if config.cotal.enabled, mesh.roster.availability == .current {
            for agent in mesh.roster.agents {
                guard let tile = config.tile(forAgent: agent.name) else { continue }
                let name = CotalRosterCards.display(agent.name) ?? "Unnamed agent"
                let status = CotalRosterCards.display(agent.reportedStatus) ?? "Unknown"
                add(name, "\(tile.label) · \(status)") { workspace in
                    let current = workspace.mesh.roster
                    guard current.availability == .current,
                          current.agents.contains(where: { $0.id == agent.id && $0.name == agent.name }),
                          workspace.config.tile(forAgent: agent.name)?.id == tile.id else { return }
                    if tile.kind == .macAnchor { workspace.returnToMac() }
                    else if let card = workspace.card(tile.id) { workspace.selectCard(card.primary) }
                }
            }
        }
        for (index, mode) in GuestGridLayout.Mode.allCases.enumerated() {
            add(mode.rawValue, "Layout") { $0.changeLayout(index: index) }
        }
        add("Zoom", "Layout") { $0.toggleZoom() }
        add("Pop Out / Snap Back", "Layout") { $0.popOutSelection() }
        let destination = displayedSelection
        for command in MediaCommand.allCases {
            let stop = command == .stop || command == .stopCamera || command == .stopAll
            if !stop && destination.flatMap({ card($0) })?.tile.kind != .rdp { continue }
            let detail: String?
            switch command {
            case .stop: detail = microphone.destination
            case .stopCamera: detail = camera.destination
            case .stopAll: detail = [microphone.destination, camera.destination].compactMap { $0 }.joined(separator: " · ")
            default: detail = destination.flatMap { card($0)?.tile.label }
            }
            add(command.rawValue, detail ?? "Off") { $0.performMediaCommand(command, id: destination) }
        }
        if let id = displayedSelection, sessions[id]?.status == .ready, let card = card(id) {
            add("Copy Screenshot", card.tile.label) { $0.copyScreenshot(id) }
            for choice in Self.watches where choice.mode != .off {
                add(choice.title, card.tile.label) { $0.armWatch(id, mode: choice.mode) }
            }
            add("Toggle Watchdog", card.tile.label) {
                $0.armWatch(id, mode: $0.presentation[id]?.watchdog.mode == .off ? .idle : .off)
            }
        }
        add(Self.numberPreference, config.window.numberShortcuts ? "On" : "Off") { $0.toggleNumbers() }
        add("Reconnect All", "Desktops") { $0.reconnectAll() }
        add("Disconnect All", "Desktops") { $0.disconnectAll() }
        add("Broadcast Mode…", "Choose desktops for keyboard and paste") { $0.chooseBroadcast() }
        add("Open Settings", "⌘,") { $0.showSettings() }
        return commands
    }

    private func matchesConnectedDesktop(_ tile: WorkspaceConfig.Tile) -> Bool {
        guard let live = connectionProfiles[tile.id] else { return false }
        return live.hasSameRDPLogin(as: tile) ||
            (live.kind == .moonlight && tile.kind == .moonlight && live.host == tile.host && live.app == tile.app)
    }

    private func canBroadcast(to target: DesktopInputTarget) -> Bool {
        guard let session = sessions[target.id], session.target == target, session.status == .ready,
              let card = card(target.id), matchesConnectedDesktop(card.tile),
              let video = card.video, video.window === window, video.hasFrame,
              !video.isHiddenOrHasHiddenAncestor else { return false }
        return !video.visibleRect.intersection(video.bounds).isEmpty
    }

    private var broadcastIsCurrent: Bool { broadcast.allSatisfy { canBroadcast(to: $0) } }

    @objc private func chooseBroadcast() {
        guard let window, window.attachedSheet == nil else { return }
        clearInput()
        let choices = orderedCards.compactMap { card -> (WorkspaceConfig.Tile, DesktopInputTarget)? in
            guard let target = sessions[card.tile.id]?.target, canBroadcast(to: target) else { return nil }
            return (card.tile, target)
        }
        _ = BroadcastPicker(window: window, desktops: choices) { [weak self] targets in
            guard let self, let first = targets.first,
                  targets.allSatisfy({ self.canBroadcast(to: $0) }) else { return }
            select(first.id)
            guard router.target == first else { return }
            broadcast = targets
            for target in targets.dropFirst() {
                sessions[target.id]?.synchronizeKeys(capsLock: NSEvent.modifierFlags.contains(.capsLock))
            }
            configureClipboard()
            for target in targets { card(target.id)?.broadcasting = true }
            banner.title = "BROADCASTING INPUT TO \(targets.count) DESKTOPS — PRESS ESC OR CLICK TO STOP"
            bannerHeight.constant = 36
            banner.isHidden = false
            self.window?.contentView?.layoutSubtreeIfNeeded()
        }
    }

    @objc private func disconnectAll() {
        releaseInput()
        for id in Set(sessions.keys).union(connecting.keys) { disconnect(id, refreshClipboard: false) }
        configureClipboard()
    }

    @objc private func reconnectAll() {
        disconnectAll()
        for card in cards where !removed.contains(card.tile.id) { connectCard(card.primary) }
    }

    @objc private func showSettings() {
        clearInput()
        settings.showVMSetup()
    }
    @objc private func addVM() {
        clearInput()
        settings.showVMSetup(address: sidebar.typedAddress)
    }
    @objc private func returnToMac() {
        guard let window else { return }
        clearInput()
        if window.styleMask.contains(.fullScreen) {
            restoreFullscreen = true
            minimizeAfterFullscreen = true
            window.toggleFullScreen(nil)
        } else {
            window.miniaturize(nil)
        }
        NSApp.hide(nil)
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        if minimizeAfterFullscreen {
            minimizeAfterFullscreen = false
            window?.miniaturize(nil)
        }
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        if restoreFullscreen {
            restoreFullscreen = false
            window?.toggleFullScreen(nil)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let window else { return true }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        return true
    }

    private func monitorInput() {
        grid.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(gridScrolled),
            name: NSView.boundsDidChangeNotification, object: grid.contentView)
        keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp]) { [weak self] event in
            let handled = MainActor.assumeIsolated {
                event.window?.isKeyWindow == true && self?.keyboard(event) == true
            }
            return handled ? nil : event
        }
        // Lock can leave the login session active. Request delivery even when
        // AppKit suspends notifications while another app has focus.
        screenEvents.addObserver(self, selector: #selector(screenLocked(_:)),
                                 name: .init("com.apple.screenIsLocked"), object: nil,
                                 suspensionBehavior: .deliverImmediately)
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification, NSWorkspace.sessionDidResignActiveNotification] {
            let observer = workspaceEvents.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if name != NSWorkspace.didWakeNotification {
                        self.stopAllMedia()
                        self.clearInput()
                    }
                    guard name != NSWorkspace.sessionDidResignActiveNotification else { return }
                    self.asleep = name == NSWorkspace.willSleepNotification
                    if self.asleep {
                        for card in self.cards where card.audible { self.updateAudio(card, visible: false) }
                    }
                    self.recoverConnections()
                }
            }
            workspaceObservers.append(observer)
        }
        network.start { [weak self] available in
            self?.online = available
            self?.recoverConnections()
        }
    }

    @objc private func screenLocked(_ notification: Notification) {
        stopAllMedia()
        clearInput()
    }

    @objc private func gridScrolled() {
        guard broadcastIsCurrent else { clearInput(); return }
        guard let target = router.target, let video = card(target.id)?.video, video.window === window,
              video.visibleRect.intersection(video.bounds).isEmpty else { return }
        clearInput()
    }

    func keyboard(_ event: NSEvent) -> Bool {
        guard let window = event.window, window.attachedSheet == nil,
              window === self.window || detached.values.contains(window) else { return false }
        if let target = router.target, card(target.id)?.window !== window { clearInput() }
        if window.firstResponder is NSTextView {
            if router.target != nil { clearInput() }
            return false
        }
        guard broadcastIsCurrent else { clearInput(); return true }
        if event.type == .keyDown, event.modifierFlags.contains(.command),
           let key = event.charactersIgnoringModifiers?.lowercased(), !key.isEmpty {
            let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
            if modifiers == .command && key == available("q") {
                releaseInput()
                return false
            }
            if (modifiers == .command && key == ",") ||
               (modifiers == [.control, .command] && key == available("f", ["ctrl", "cmd"])) {
                clearInput()
                return false
            }
        }
        let captured = router.target != nil || router.isConsumedKey(event.keyCode)
        // Release every recipient before interpreting a configured host shortcut such as Control-Escape.
        if !broadcast.isEmpty, event.keyCode == 53, event.type == .keyDown { clearInput() }
        let effects: [NativeInputEffect]
        if event.type == .flagsChanged {
            if event.keyCode == 0x39, let target = router.target {
                for session in keyboardRecipients(for: target) {
                    if session.target.transport == .moonlight {
                        session.key(event.keyCode, down: true, repeated: false)
                        session.key(event.keyCode, down: false, repeated: false)
                    } else {
                        session.synchronizeKeys(capsLock: event.modifierFlags.contains(.capsLock))
                    }
                }
                return true
            }
            guard let family = NativeModifier(code: event.keyCode) else { return false }
            effects = router.modifier(code: event.keyCode, down: modifierIsDown(event, family: family))
        } else {
            let keyDown = event.type == .keyDown
            if keyDown {
                // A new key window never saw modifiers pressed before it took focus.
                for family in [NativeModifier.command, .control, .option, .shift] {
                    let (flag, left, right) = modifierKeys(family)
                    guard event.modifierFlags.contains(flag), !router.isModifierHeld(left.0),
                          !router.isModifierHeld(right.0) else { continue }
                    let code = event.modifierFlags.rawValue & right.1 == 0 ? left.0 : right.0
                    _ = router.modifier(code: code, down: true)
                }
            }
            effects = router.key(code: event.keyCode, down: keyDown, repeat: keyDown && event.isARepeat,
                                 pasteKey: config.clipboard.mode != "none" &&
                                    event.characters(byApplyingModifiers: .command)?.lowercased() == "v")
        }
        apply(effects)
        return captured || !effects.isEmpty
    }

    private func modifierKeys(_ family: NativeModifier) -> (NSEvent.ModifierFlags, (UInt16, UInt), (UInt16, UInt)) {
        switch family {
        case .shift: return (.shift, (0x38, 0x02), (0x3c, 0x04))
        case .control: return (.control, (0x3b, 0x01), (0x3e, 0x2000))
        case .option: return (.option, (0x3a, 0x20), (0x3d, 0x40))
        case .command: return (.command, (0x37, 0x08), (0x36, 0x10))
        }
    }

    private func modifierIsDown(_ event: NSEvent, family: NativeModifier) -> Bool {
        let (familyFlag, left, right) = modifierKeys(family)
        guard event.modifierFlags.contains(familyFlag) else { return false }
        let flags = event.modifierFlags.rawValue
        if flags & (left.1 | right.1) != 0 {
            return flags & (event.keyCode == left.0 ? left.1 : right.1) != 0
        }
        return !router.isModifierHeld(event.keyCode)
    }

    @objc private func clearInput() {
        let wasBroadcasting = !broadcast.isEmpty
        releaseInput()
        if wasBroadcasting { configureClipboard() } else { updateClipboardScope() }
    }

    // Disconnect must remove departing sessions before resuming automatic sharing.
    private func releaseInput() {
        cancelPaste()
        if config.window.followFocusAudio == true, let target = router.target { stopAudio(target.id) }
        apply(router.deactivate())
        if !broadcast.isEmpty {
            for target in broadcast { card(target.id)?.broadcasting = false }
            broadcast.removeAll()
            banner.isHidden = true
            bannerHeight.constant = 0
        }
        for card in cards where card.selected { card.selected = false }
    }

    private func keyboardRecipients(for target: DesktopInputTarget) -> [any NativeDesktopSession] {
        (broadcast.isEmpty ? [target] : broadcast).compactMap { recipient in
            guard let session = sessions[recipient.id], session.target == recipient else { return nil }
            return session
        }
    }

    private func apply(_ effects: [NativeInputEffect]) {
        for effect in effects {
            switch effect {
            case .palette:
                showPalette()
            case let .focusDesktop(number):
                focusDesktop(at: number - 1)
            case let .layout(index):
                changeLayout(index: index)
            case .popOut:
                popOutSelection()
            case let .paste(target, terminal):
                pasteToGuest(target, terminal: terminal)
            case .zoom:
                toggleZoom()
            case .mac:
                returnToMac()
            case let .disconnect(target):
                disconnect(target.id)
            case let .media(command):
                performMediaCommand(command, id: displayedSelection)
            case let .key(target, code, down, repeatKey):
                for session in keyboardRecipients(for: target) {
                    session.key(code, down: down, repeated: repeatKey)
                }
            case let .pointer(target, event):
                guard let session = sessions[target.id], session.target == target else { continue }
                session.pointer(event)
            }
        }
    }

    private func cancelPaste() {
        for task in pendingPastes.values { task.cancel() }
        pendingPastes.removeAll()
    }

    private func pasteToGuest(_ target: DesktopInputTarget, terminal: Bool) {
        guard target == router.target else { return }
        guard broadcastIsCurrent else { clearInput(); return }
        guard pendingPastes.isEmpty else {
            card(target.id)?.showPasteError("A paste is already in progress.")
            return
        }
        for session in keyboardRecipients(for: target) {
            beginPaste(to: session, terminal: terminal)
        }
    }

    private func beginPaste(to session: any NativeDesktopSession, terminal: Bool) {
        let target = session.target
        guard session.status == .ready, let card = card(target.id) else { return }
        do {
            let stillSelected: @MainActor () -> Bool = { [weak self] in
                guard let self else { return false }
                guard broadcastIsCurrent else { clearInput(); return false }
                return true
            }
            let paste: @MainActor () async throws -> Void
            if target.transport == .moonlight, card.clipboardConnected, let clipboard {
                let revision = pasteboard.changeCount
                _ = try GuestPasteText(pasteboard.string(forType: .string), limit: config.clipboard.maxBytes)
                paste = {
                    try await clipboard.push(to: target.id, revision: revision)
                    try Task.checkCancellation()
                    guard stillSelected(), session.status == .ready else { throw GuestPasteError.unavailable }
                    session.pressPasteKeys(terminal: terminal)
                }
            } else {
                paste = try rdpClipboard.preparePaste(to: session, terminal: terminal, limit: config.clipboard.maxBytes,
                                                      stillSelected: stillSelected)
            }
            card.showPasteError(nil)
            pendingPastes[target.id] = Task {
                do {
                    try await paste()
                    if !Task.isCancelled { card.showPasteError(nil) }
                } catch {
                    if !Task.isCancelled { card.showPasteError(error.localizedDescription) }
                }
                if !Task.isCancelled { self.pendingPastes[target.id] = nil }
            }
        } catch { card.showPasteError(error.localizedDescription) }
    }

    private func select(_ id: String, reveal: Bool = true) {
        guard let card = card(id) else { return }
        microphone.focusChanged(to: id)
        camera.focusChanged(to: id)
        if !broadcast.isEmpty && !card.broadcasting { clearInput() }
        if offlineCollapsed, sidebar.states[id] == nil, detached[id] == nil { toggleOffline() }
        if layoutMode == .split, detached[id] == nil, splitPins.count == 2, !splitPins.contains(id) {
            let available = orderedCards.map(\.tile.id)
            if splitPins.allSatisfy({ detached[$0] == nil && available.contains($0) }) { splitPins[1] = id }
        }
        selected = id
        if zoomed != nil && detached[id] == nil { zoomed = id }
        if layoutMode != .grid || zoomed != nil { layoutGrid() }
        guard let owner = card.window else { clearInput(); return }
        if reveal && owner === window {
            grid.layoutSubtreeIfNeeded()
            card.scrollToVisible(card.bounds)
        }
        if !owner.isKeyWindow { owner.makeKeyAndOrderFront(nil) }
        let session = sessions[id]
        if session?.status == .ready, !matchesConnectedDesktop(card.tile) {
            clearInput()
            card.showToast("Reconnect to use the edited profile")
            return
        }
        let target = session.flatMap { $0.status == .ready && card.video?.hasFrame == true ? $0.target : nil }
        let changed = router.target != target
        if changed { cancelPaste() }
        if changed && config.window.followFocusAudio == true {
            if let previous = router.target { stopAudio(previous.id) }
            if let target {
                unmuted.insert(target.id)
                updateAudio(card, visible: card.video?.isVisibleForPresentation == true)
            }
        }
        owner.makeFirstResponder(owner.contentView)
        apply(router.focus(target))
        if changed, target != nil { session?.synchronizeKeys(capsLock: NSEvent.modifierFlags.contains(.capsLock)) }
        updateClipboardScope()
        for other in cards { other.selected = other === card && target != nil }
    }

    @objc private func selectCard(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        if removed.contains(id) { addBack(sender) }
        select(id)
    }

    @objc private func toggleAudio(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let card = card(id), sessions[id]?.status == .ready else { return }
        if config.window.followFocusAudio == true && router.target?.id != id {
            select(id)
            return
        }
        if !unmuted.insert(id).inserted { unmuted.remove(id) }
        updateAudio(card, visible: card.video?.isVisibleForPresentation == true)
    }

    private func updateAudio(_ card: NativeTileCard, visible: Bool) {
        let id = card.tile.id
        let play = visible && !asleep && unmuted.contains(id)
        guard play != card.audible else { return }
        sessions[id]?.setAudioEnabled(play)
        card.audible = play
    }

    private func stopAudio(_ id: String) {
        unmuted.remove(id)
        if let card = card(id) { updateAudio(card, visible: false) }
    }

    @objc private func sendClipboard(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let card = card(id), card.hasLiveDesktop, card.clipboardConnected else { return }
        if sessions[id] is any RDPClipboardSession {
            do { try rdpClipboard.sendCurrent(to: id) }
            catch { card.showPasteError(error.localizedDescription) }
        } else if let clipboard {
            let revision = pasteboard.changeCount
            Task {
                do {
                    try await clipboard.push(to: id, revision: revision)
                    card.showToast("Copied to \(card.tile.label)")
                } catch { card.showPasteError(error.localizedDescription) }
            }
        }
    }

    private func point(at id: String, event: GuestPointerEvent) {
        guard card(id)?.isThumbnail != true else { return }
        if case .button(_, down: true, at: _) = event { select(id, reveal: false) }
        guard let target = sessions[id]?.target else { return }
        apply(router.pointer(target: target, event: event))
    }

    @objc private func connectCard(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let card = card(id) else { return }
        let tile = card.tile
        let status = sessions[tile.id]?.status
        if case .needsCertificateTrust = status {
            disconnect(tile.id)
            return
        }
        if connecting[tile.id] != nil || status == .ready || status == .connecting {
            disconnect(tile.id)
            return
        }
        // The transport can finish between the last frame update and a click.
        let rejectedLogin = status == .signInRequired &&
            connectionProfiles[tile.id]?.hasSameRDPLogin(as: tile) == true
        if sessions[tile.id] != nil { disconnect(tile.id) }
        if rejectedLogin { card.showEnded(.signInRequired) }
        clearInput()
        if tile.kind == .moonlight {
            connectMoonlight(card)
            return
        }
        guard tile.kind == .rdp else { return }
        guard (tile.width ?? 0) <= 8192, (tile.height ?? 0) <= 8192 else {
            card.showEnded(.failed("Set the desktop width and height to 8192 pixels or less in VM Setup."))
            return
        }
        guard let (profile, credentials, remember) = rdpLogin(for: tile, promptForSignIn: card.needsRDPSignIn) else { return }
        startRDP(profile, in: card, credentials: credentials, remember: remember)
    }

    func startRDP(_ tile: WorkspaceConfig.Tile, in card: NativeTileCard,
                  credentials: (username: String?, password: String?), remember: Bool = false) {
        generation += 1
        let connection = RDPDesktopSession(
            tile: tile, generation: generation, username: credentials.username, password: credentials.password,
            remember: remember, media: microphone.routeForConnection(tile.id, generation: generation, cameraEnabled: camera.enabled)
        )
        if let connection {
            attach(connection, profile: tile)
            let saved = remember && tile.certificateSHA256 != nil
            if saved || credentials.password == nil, recovery[tile.id] == nil {
                let username = credentials.username
                recovery[tile.id] = Recovery(profile: tile) { [weak self, weak card] in
                    guard let self, let card else { return }
                    let password = saved ? username.flatMap { self.lookupPassword(card.tile, $0) } : nil
                    guard !saved || password != nil else {
                        recovery[card.tile.id] = nil
                        card.showEnded(.signInRequired)
                        return
                    }
                    startRDP(card.tile, in: card, credentials: (username, password), remember: saved)
                }
            }
            card.showConnecting()
        } else {
            sessions[tile.id] = nil
            recovery[tile.id] = nil
            card.showEnded(.failed("Unable to start connection."))
        }
    }

    func attach(_ session: any NativeDesktopSession, profile: WorkspaceConfig.Tile,
                reconnect: (@MainActor () -> Void)? = nil) {
        if microphone.owner == profile.id { microphone.stop() }
        if camera.owner == profile.id { camera.stop() }
        if card(profile.id)?.broadcasting == true { clearInput() }
        stopAudio(profile.id)
        if connectionProfiles[profile.id] == nil, let pending = connecting.removeValue(forKey: profile.id) {
            pending.cancel()
            recovery[profile.id] = nil
        }
        if let reconnect { recovery[profile.id] = Recovery(profile: profile, restart: reconnect) }
        connectionProfiles[profile.id] = profile
        sessions[profile.id] = session
        presentation[profile.id] = DesktopPresentation()
        paceFrames(every: 1.0 / 60)
    }

    private func canRecover(_ tile: WorkspaceConfig.Tile) -> Bool {
        guard tile.autoReconnect ?? config.window.autoReconnect ?? true,
              let original = recovery[tile.id]?.profile else { return false }
        return original.hasSameRDPLogin(as: tile) ||
            (tile.kind == .moonlight && original.kind == .moonlight && original.host == tile.host &&
             original.app == tile.app && original.width == tile.width && original.height == tile.height && original.fps == tile.fps)
    }

    @objc private func trustDesktop(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let card = card(id),
              let session = sessions[id], session.target.transport == .rdp,
              case let .needsCertificateTrust(fingerprint) = session.status,
              let original = connectionProfiles[id], let attempted = session.loginForTrustRetry else { return }
        guard card.trustFingerprint == fingerprint else {
            card.showTrustRequest(for: original, fingerprint: fingerprint)
            return
        }
        disconnect(id)
        do {
            let updated = try store.trustRDP(fingerprint, for: original)
            // A VM Setup edit made while approval was pending still belongs to the unpinned profile.
            let login = settings.takeRDPCredentials(for: original) ?? attempted
            applySettings(updated)
            guard let tile = updated.tiles.first(where: { $0.id == id }) else { return }
            var saved = false
            if login.remember, let user = login.username, let secret = login.password {
                saved = saveRDPPassword(secret, for: tile, username: user)
            }
            startRDP(tile, in: card, credentials: (login.username, login.password), remember: saved)
        } catch {
            card.status.stringValue = error.localizedDescription
            card.status.toolTip = error.localizedDescription
        }
    }

    private func configureHostActions(_ card: NativeTileCard, connectedProfile: WorkspaceConfig.Tile?) {
        let tile = card.tile
        // A saved endpoint can change while the card is still displaying its predecessor.
        if let old = connectedProfile,
           old.kind != tile.kind || old.host != tile.host || old.port != tile.port || old.username != tile.username {
            hostActions.removeValue(forKey: tile.id)?.stop()
            return
        }
        let actions = hostActions[tile.id] ?? TileHostActions(card: card, operations: hostOperations)
        hostActions[tile.id] = actions
        let session = connectedProfile == nil ? nil : sessions[tile.id]
        actions.update(profile: tile, target: session?.status == .ready ? session?.target : nil,
                       visible: card.video?.isVisibleForPresentation == true, now: uptime())
    }

    private func retireTile(_ id: String) {
        if microphone.owner == id { microphone.stop() }
        if camera.owner == id { camera.stop() }
        stopAudio(id)
        if let card = card(id), !removed.contains(id) { configureHostActions(card, connectedProfile: nil) }
    }

    private func disconnect(_ id: String, refreshClipboard: Bool = true) {
        if router.target?.id == id || card(id)?.broadcasting == true { releaseInput() }
        retireTile(id)
        recovery[id] = nil
        connecting.removeValue(forKey: id)?.cancel()
        sessions.removeValue(forKey: id)?.disconnect()
        presentation[id] = nil
        if sessions.isEmpty { paceFrames(every: nil) }
        connectionProfiles.removeValue(forKey: id)
        updateState(id, .disconnected)
        if refreshClipboard { configureClipboard() }
        if let card = cards.first(where: { $0.tile.id == id }) {
            card.hideTrustRequest()
            card.updateProfile(card.tile, pendingReconnect: false)
            card.video?.clearFrame()
            card.hasLiveDesktop = false
            if !card.needsRDPSignIn {
                card.showEnded(.disconnected)
                card.primary.title = "Connect"
            }
        }
    }

    private func paceFrames(every interval: TimeInterval?) {
        guard interval != frames?.timeInterval else { return }
        frames?.invalidate()
        frames = nil
        guard let interval else { return }
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshFrames() }
        }
        timer.tolerance = interval * 0.05
        frames = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func refreshFrames() {
        if !broadcastIsCurrent { clearInput() }
        let now = uptime()
        var interval = 0.25
        for card in cards {
            guard let session = sessions[card.tile.id] else { continue }
            let status = session.status
            updateState(card.tile.id, status)
            switch status {
            case let .needsCertificateTrust(fingerprint):
                if let profile = connectionProfiles[card.tile.id] {
                    card.showTrustRequest(for: profile, fingerprint: fingerprint)
                }
            case .connecting:
                interval = min(interval, 0.05)
                card.hasLiveDesktop = false
                card.showConnecting()
            case .ready:
                let id = card.tile.id
                guard var display = presentation[id] else { continue }
                let visible = card.video?.isVisibleForPresentation == true
                microphone.visibilityChanged(for: id, visible: visible)
                camera.visibilityChanged(for: id, visible: visible)
                updateAudio(card, visible: visible)
                hostActions[id]?.update(profile: card.tile, target: session.target, visible: visible, now: now)
                let present = display.shouldPresent(revision: session.frameRevision,
                    visible: visible, thumbnail: card.isThumbnail,
                    streaming: session.target.transport == .moonlight, now: now)
                card.showReady(session, present: present)
                if now >= display.nextObservation {
                    display.nextObservation = now + 1
                    if let alert = display.watchdog.observe(lastDamageTime: session.lastDamageTime,
                        visualFingerprint: card.video?.visualFingerprint(), now: now) {
                        notifications.post(target: session.target, label: card.tile.label, mode: alert)
                    }
                    card.activity = display.watchdog.activity(now: now)
                }
                if session.target.transport == .rdp && card.tile.dynamicResolution == true {
                    let enlarged = zoomed == id || detached[id] != nil || (layoutMode == .hero && !card.isThumbnail)
                    let pixels = visible && enlarged ? card.video.map { $0.convertToBacking($0.bounds).size } : nil
                    if let size = display.resize(for: pixels, now: now) {
                        session.requestResize(width: Int(size.width), height: Int(size.height))
                    }
                }
                interval = min(interval, display.interval(now: now))
                presentation[id] = display
            case .disconnected, .failed, .signInRequired:
                if router.target == session.target { clearInput() }
                retireTile(card.tile.id)
                let transient = session.allowsAutomaticReconnect
                connecting.removeValue(forKey: card.tile.id)?.cancel()
                sessions.removeValue(forKey: card.tile.id)
                presentation[card.tile.id] = nil
                session.disconnect()
                let original = connectionProfiles.removeValue(forKey: card.tile.id)
                if original != nil {
                    card.updateProfile(card.tile, pendingReconnect: false)
                    configureClipboard()
                }
                card.video?.clearFrame()
                card.hasLiveDesktop = false
                if status == .signInRequired && original?.hasSameRDPLogin(as: card.tile) != true {
                    card.showEnded(.disconnected)
                } else {
                    card.showEnded(status)
                }
                scheduleRetry(card, status: status, transient: transient)
            }
        }
        paceFrames(every: sessions.isEmpty ? nil : interval)
        if now >= nextClipboardPoll {
            nextClipboardPoll = now + 0.12
            updateClipboardScope()
            rdpClipboard.poll()
        }
        scheduleFrameSample()
    }

    private func recoverConnections() {
        for card in cards {
            let tile = card.tile, id = tile.id
            guard canRecover(tile), let host = tile.host,
                  let port = UInt16(exactly: tile.kind == .moonlight ? 47989 : tile.port ?? 3389),
                  sessions[id]?.status == .ready || (connecting[id] != nil && connectionProfiles[id] == nil) else { continue }
            connecting[id]?.cancel()
            guard !asleep && online else {
                if sessions[id] == nil { card.status.stringValue = "Waiting for network…" }
                continue
            }
            let original = sessions[id]?.target
            connecting[id] = Task { [weak self, recoveryProbe] in
                let reachable = await recoveryProbe(host, port)
                guard !Task.isCancelled, let self, let job = recovery[id],
                      sessions[id]?.target == original, canRecover(card.tile) else { return }
                connecting[id] = nil
                if original != nil {
                    guard sessions[id]?.status == .ready else { return }
                    disconnect(id)
                    recovery[id] = job
                }
                if reachable { job.restart() }
                else { scheduleRetry(card, status: .failed("Host unreachable."), transient: true) }
            }
        }
    }

    private func scheduleRetry(_ card: NativeTileCard, status: NativeDesktopStatus, transient: Bool) {
        let id = card.tile.id
        guard canRecover(card.tile), let seconds = recovery[id]?.schedule.retry(after: status, transient: transient) else {
            recovery[id] = nil
            return
        }
        card.primary.title = "Cancel"
        card.status.stringValue = asleep || !online ? "Waiting for network…" : "Retrying in \(seconds)s"
        connecting[id] = Task { [weak self] in
            guard self?.asleep == false, self?.online == true else { return }
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.connecting[id] = nil
            self?.recovery[id]?.restart()
        }
    }

    private func scheduleFrameSample() {
        guard let nextFrameSample, frameSampling == nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= nextFrameSample else { return }
        self.nextFrameSample = now + 1
        frameSampling = Task { [weak self] in
            guard let self else { return }
            defer { frameSampling = nil }
            let encoder = JSONEncoder()
            for card in cards {
                guard !Task.isCancelled else { return }
                guard let video = card.video, let session = sessions[card.tile.id], session.status == .ready else { continue }
                let target = session.target
                guard let sample = await video.frameSample(for: target),
                      !Task.isCancelled, sessions[target.id]?.target == target,
                      sessions[target.id]?.status == .ready, var data = try? encoder.encode(sample) else { continue }
                data.append(0x0a)
                try? FileHandle.standardError.write(contentsOf: data)
            }
        }
    }

    func connectMoonlight(_ card: NativeTileCard,
                          load: @escaping (String) throws -> SunshinePairing? = SunshinePairing.load,
                          pair: @escaping (String, String) async throws -> SunshinePairing = SunshineClient.pair) {
        let tile = card.tile
        guard let host = tile.host else { return }
        var firstAttempt = true
        startMoonlight(card) {
            let mayPair = firstAttempt
            firstAttempt = false
            let pairing: SunshinePairing
            if let saved = try load(host) {
                pairing = saved
            } else {
                guard mayPair else { throw SunshineControlError.notPaired }
                let pin = String(format: "%04d", Int.random(in: 0...9999))
                card.status.stringValue = "Enter PIN \(pin) in Sunshine."
                pairing = try await pair(host, pin)
                try Task.checkCancellation()
                try pairing.save(host: host)
            }
            card.status.stringValue = "Preparing desktop stream…"
            return try await SunshineClient.prepare(tile: tile, pairing: pairing)
        }
    }

    func startMoonlight(_ card: NativeTileCard,
                        prepare: @escaping @MainActor () async throws -> SunshinePreparedStream) {
        let tile = card.tile
        guard sessions[tile.id] == nil, connecting[tile.id] == nil else { return }
        generation += 1
        let generation = generation
        card.showConnecting()
        card.status.stringValue = "Connecting to Sunshine…"
        connectionProfiles[tile.id] = tile
        updateState(tile.id, .connecting)
        if recovery[tile.id] == nil {
            recovery[tile.id] = Recovery(profile: tile) { [weak self, weak card] in
                guard let card else { return }
                self?.startMoonlight(card, prepare: prepare)
            }
        }
        connecting[tile.id] = Task { [weak self] in
            do {
                try await MoonlightDesktopSession.waitForRetirement(of: tile.id)
                try Task.checkCancellation()
                let prepared = try await prepare()
                try Task.checkCancellation()
                guard let desktop = MoonlightDesktopSession(tile: tile, prepared: prepared, generation: generation) else {
                    throw SunshineControlError.connectionUnavailable
                }
                self?.attach(desktop, profile: tile)
                self?.connecting[tile.id] = nil
            } catch {
                guard !Task.isCancelled else { return }
                self?.connecting[tile.id] = nil
                self?.connectionProfiles.removeValue(forKey: tile.id)
                self?.configureHostActions(card, connectedProfile: nil)
                self?.configureClipboard()
                card.updateProfile(card.tile, pendingReconnect: false)
                let status = NativeDesktopStatus.failed(error.localizedDescription)
                card.showEnded(status)
                self?.updateState(tile.id, .disconnected)
                self?.scheduleRetry(card, status: status, transient: error as? SunshineControlError == .networkUnavailable)
            }
        }
    }

    var lookupPassword: (WorkspaceConfig.Tile, String) -> String? = RDPCredentials.password
    var savePassword: (String, WorkspaceConfig.Tile, String) -> OSStatus = RDPCredentials.save
    var presentAlert: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }

    private func rdpLogin(for tile: WorkspaceConfig.Tile, promptForSignIn: Bool)
        -> (WorkspaceConfig.Tile, (username: String?, password: String?), Bool)? {
        if let login = settings.takeRDPCredentials(for: tile) {
            return (tile, (login.username, login.password), login.remember)
        }
        if !promptForSignIn, tile.certificateSHA256 != nil, let username = tile.username,
           let password = lookupPassword(tile, username) {
            return (tile, (username, password), true)
        }
        let username = NSTextField(string: tile.username ?? "")
        username.placeholderString = #"User name, DOMAIN\user or user@domain"#
        let password = NSSecureTextField()
        password.placeholderString = "Password"
        let remember = NSButton(checkboxWithTitle: "Save in Keychain", target: nil, action: nil)
        let fields = NSStackView(views: [username, password, remember])
        fields.orientation = .vertical
        fields.alignment = .leading
        fields.frame = CGRect(x: 0, y: 0, width: 310, height: 100)
        username.widthAnchor.constraint(equalTo: fields.widthAnchor).isActive = true
        password.widthAnchor.constraint(equalTo: fields.widthAnchor).isActive = true
        let alert = NSAlert()
        alert.messageText = "Connect to \(tile.label)"
        let loginHelp = "Use your Windows account password or the Remote Desktop login configured in GNOME or KDE."
        alert.informativeText = loginHelp + (promptForSignIn
            ? " Check that the account has remote access. A Windows Hello PIN only unlocks the PC locally."
            : " If the host shows its own sign-in screen, you can leave the password blank here.")
        alert.accessoryView = fields
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = username.stringValue.isEmpty ? username : password
        guard presentAlert(alert) == .alertFirstButtonReturn else { return nil }
        let login = username.stringValue.isEmpty ? nil : username.stringValue
        let secret = password.stringValue.isEmpty ? nil : password.stringValue
        var profile = tile
        if remember.state == .on, let login, let secret {
            do {
                let updated = try store.saveRDPUsername(login, for: tile)
                guard let saved = updated.tiles.first(where: { $0.id == tile.id }) else { throw WorkspaceEditError.noProfile }
                profile = saved
                applySettings(updated)
            } catch {
                NSAlert(error: error).runModal()
                return nil
            }
            let reuse = profile.certificateSHA256 == nil || saveRDPPassword(secret, for: profile, username: login)
            return (profile, (login, secret), reuse)
        }
        return (profile, (login, secret), false)
    }

    private func saveRDPPassword(_ secret: String, for profile: WorkspaceConfig.Tile, username: String) -> Bool {
        if savePassword(secret, profile, username) == errSecSuccess { return true }
        let failure = NSAlert()
        failure.messageText = "Could not save the RDP password in Keychain."
        failure.addButton(withTitle: "Continue")
        failure.runModal()
        return false
    }

    private func renderRoster() {
        let roster = mesh.roster
        let groups = CotalRosterCards.groups(config: config, roster: roster)
        for (tile, agents) in zip(config.tiles, groups) where tile.kind != .macAnchor {
            card(tile.id)?.showAgents(config.cotal.enabled ? agents : [], stale: roster.availability != .current)
        }
        sidebar.render(config: config, roster: roster, removed: removed) { title, id, restoring in
            let mac = self.config.tiles.contains { $0.kind == .macAnchor && $0.id == id }
            let action = restoring ? #selector(self.addBack(_:)) : mac ? #selector(self.returnToMac) : #selector(self.selectCard(_:))
            let button = NSButton(title: title, target: self, action: action)
            button.identifier = NSUserInterfaceItemIdentifier(id)
            return button
        }
    }
}

extension NativeWorkspace {
    private func restoreMediaShortcuts() {
        let skipped = router.restoreMediaShortcuts(microphone.shortcuts)
        guard skipped != skippedMediaShortcuts else { return }
        skippedMediaShortcuts = skipped
        guard !skipped.isEmpty, let window else { return }
        let alert = NSAlert()
        alert.messageText = "Some media shortcuts are unavailable"
        alert.informativeText = "Check these shortcuts in Settings → Keybindings.\n" +
            skipped.map(\.rawValue).joined(separator: "\n")
        alert.addButton(withTitle: "Edit Keybindings…")
        alert.addButton(withTitle: "Later")
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.settings.showKeybindings() }
        }
    }

    private func makeMediaBanner() -> NSButton {
        let button = NSButton(title: "", target: self, action: #selector(stopAllMedia))
        button.isHidden = true
        button.isBordered = false
        button.wantsLayer = true
        button.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.24).cgColor
        button.font = .boldSystemFont(ofSize: 13)
        button.cell?.lineBreakMode = .byTruncatingTail
        return button
    }

    private func updateMedia() {
        if microphone.owner != nil || microphone.testing || camera.owner != nil || camera.previewing { dismissMediaNotice() }
        let destinations = [
            microphone.destination.map { "Microphone \(microphone.state.title)  ·  \($0)" },
            camera.destination.map { "Camera \(camera.state.rawValue)  ·  \($0)" }
        ].compactMap { $0 }
        let height: CGFloat = destinations.isEmpty ? 0 : 32
        let title = destinations.isEmpty ? "" : (["Stop All"] + destinations).joined(separator: "  ·  ")
        func update(_ button: NSButton) {
            button.title = title
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.isHidden = height == 0
        }
        update(mediaBanner)
        mediaHeight?.constant = height
        for card in cards where card.tile.kind == .rdp {
            card.showMicrophone(microphone.owner == card.tile.id ? microphone.state : .off)
            card.showCamera(camera.owner == card.tile.id ? camera.state : .off)
        }
        for (id, other) in detached {
            guard let content = other.contentView as? WorkspaceContentView,
                  let button = content.mediaBanner else { continue }
            var frame = content.bounds
            frame.size.height = max(0, frame.height - height)
            card(id)?.frame = frame
            button.frame = NSRect(x: 0, y: frame.maxY, width: frame.width, height: height)
            update(button)
        }
        settings.updateMicrophoneTest()
        settings.updateCameraPreview()
    }

    @objc private func stopAllMedia() {
        camera.stop()
        microphone.stop()
    }

    @objc private func selectCamera(_ item: NSMenuItem) {
        performMediaCommand(.selectCamera, id: item.representedObject as? String)
    }

    @objc private func toggleCamera(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        performMediaCommand(camera.owner == id ? .stopCamera : .shareCamera, id: id)
    }

    private func chooseCamera(for tile: WorkspaceConfig.Tile) {
        let device = camera.devicePicker(for: tile.id)
        let quality = camera.qualityPicker(for: tile.id)
        let choices = NSStackView(views: [device, quality])
        choices.orientation = .vertical
        choices.frame = NSRect(x: 0, y: 0, width: 320, height: 64)
        let alert = NSAlert()
        alert.messageText = "Camera for \(tile.label)"
        alert.informativeText = "Changing the camera or quality stops sharing. These choices stay on this Mac."
        alert.accessoryView = choices
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        guard presentAlert(alert) == .alertFirstButtonReturn, card(tile.id)?.tile == tile else { return }
        camera.selectItem(device, for: tile.id)
        camera.setQuality(quality.selectedItem?.representedObject as? CameraQuality, for: tile.id)
    }

    @objc private func selectMicrophone(_ item: NSMenuItem) {
        performMediaCommand(.select, id: item.representedObject as? String)
    }

    private func chooseMicrophone(for tile: WorkspaceConfig.Tile) {
        let picker = microphone.devicePicker(for: tile.id)
        let alert = NSAlert()
        alert.messageText = "Microphone for \(tile.label)"
        alert.informativeText = microphone.owner == tile.id
            ? "Changing the device stops sharing. Click the microphone to share again."
            : "This choice stays on this Mac. It only applies to this desktop."
        alert.accessoryView = picker
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        guard presentAlert(alert) == .alertFirstButtonReturn, card(tile.id)?.tile == tile else { return }
        microphone.selectItem(picker, for: tile.id)
    }

    @objc private func toggleMicrophone(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        performMediaCommand(microphone.owner == id ? .stop : .share, id: id)
    }

    private func performMediaCommand(_ command: MediaCommand, id: String?) {
        if command == .stopAll { return stopAllMedia() }
        if command == .stop { return microphone.stop() }
        if command == .stopCamera { return camera.stop() }
        guard let id, let card = card(id), card.tile.kind == .rdp else { return }
        clearInput()
        if command == .select { return chooseMicrophone(for: card.tile) }
        if command == .selectCamera { return chooseCamera(for: card.tile) }
        let video = command == .shareCamera
        let name = video ? "camera" : "microphone"
        guard (video ? camera.owner : microphone.owner) != id, !asleep, !terminating,
              let session = sessions[id], session.status == .ready else { return }
        guard (video ? camera.enabled : microphone.enabled) else { return settings.showAudioVideo() }
        let tile = card.tile
        guard let route = video ? session.camera : session.microphone, matchesConnectedDesktop(tile) else {
            let alert = NSAlert()
            alert.messageText = "Reconnect \(tile.label) to enable \(name) sharing?"
            alert.informativeText = "This ends the current connection. After reconnecting, click the \(name) again to share."
            alert.addButton(withTitle: "Reconnect")
            alert.addButton(withTitle: "Cancel")
            if presentAlert(alert) == .alertFirstButtonReturn, sessions[id] === session,
               card.tile == tile, !asleep, !terminating {
                disconnect(id)
                connectCard(card.primary)
            }
            return
        }
        let destination = "\(tile.label) (\(tile.host ?? tile.id))"
        if video {
            guard let device = camera.device(for: id) else { return cameraProblem(.device) }
            camera.share(route, label: destination, device: device) { previous in
                let alert = NSAlert()
                alert.messageText = previous.map { "Move \(device.name) from \($0) to \(destination)?" }
                    ?? "Share \(device.name) with \(destination)?"
                alert.informativeText = "Apps on this desktop can see video until you stop sharing. Switching desktops keeps sharing on by default. Click Stop All to end sharing."
                alert.addButton(withTitle: previous == nil ? "Share Camera" : "Move Camera")
                alert.addButton(withTitle: "Cancel")
                return presentAlert(alert) == .alertFirstButtonReturn && !asleep && !terminating &&
                    camera.enabled && sessions[id] === session && session.status == .ready &&
                    session.camera === route && card.tile == tile && camera.device(for: id) == device
            }
            return
        }
        guard let device = microphone.device(for: id) else { return microphoneProblem(.device) }
        microphone.share(route, label: destination, device: device) { previous in
            let alert = NSAlert()
            alert.messageText = previous.map { "Move \(device.name) from \($0) to \(destination)?" }
                ?? "Share \(device.name) with \(destination)?"
            alert.informativeText = "Apps on this desktop can listen until you click Stop All or disconnect. Switching desktops or muting playback keeps sharing on."
            alert.addButton(withTitle: previous == nil ? "Share Microphone" : "Move Microphone")
            alert.addButton(withTitle: "Cancel")
            return presentAlert(alert) == .alertFirstButtonReturn && !asleep && !terminating &&
                microphone.enabled && sessions[id] === session && session.status == .ready &&
                session.microphone === route && card.tile == tile && microphone.device(for: id) == device
        }
    }

    private func microphoneProblem(_ problem: MicrophoneProblem) {
        guard !terminating, window != nil else { return }
        let title = problem == .outputChanged ? "The Mac audio output changed" : "Microphone unavailable"
        let detail: String
        switch problem {
        case .permission:
            detail = "Allow Sheprdr to use the microphone in Privacy & Security, then try again."
        case .device:
            detail = "Reconnect the input or choose More → Select Microphone on the desktop."
        case .outputChanged:
            detail = "Sheprdr stopped the microphone. Share or test again to use echo cancellation with the new output."
        case .capture:
            detail = "Check your Mac input and output devices. Try Test Microphone in Settings → Audio & Video."
        case .channel:
            detail = "Check recording redirection on the remote computer, then reconnect this desktop."
        }
        showMediaProblem(title, detail, settingsAction: problem == .permission ? #selector(openMicrophoneSettings) : nil)
    }

    private func cameraProblem(_ problem: CameraProblem) {
        guard !terminating, window != nil else { return }
        let detail: String
        switch problem {
        case .permission: detail = "Allow Sheprdr to use the camera in Privacy & Security, then try again."
        case .device: detail = "Reconnect the camera or choose More → Select Camera on the desktop."
        case .channel: detail = "Check camera redirection on the Windows desktop, then reconnect."
        case .encoder: detail = "Hardware video encoding is unavailable. Close other video apps or try Low quality."
        case .format: detail = "Choose a lower quality in Settings → Audio & Video or use another camera."
        case .capture: detail = "Close other camera apps and try Preview Camera in Settings → Audio & Video."
        }
        showMediaProblem("Camera unavailable", detail, settingsAction: problem == .permission ? #selector(openCameraSettings) : nil)
    }

    private func showMediaProblem(_ title: String, _ detail: String, settingsAction: Selector?) {
        dismissMediaNotice()
        // A nested modal loop stalls paste and reconnect tasks. A sheet is
        // fine in Settings, but would also block keyboard input to a guest.
        if settings.window.isVisible && router.target == nil {
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = detail
            if settingsAction != nil {
                alert.addButton(withTitle: "Open System Settings")
                alert.addButton(withTitle: "Cancel")
            }
            alert.beginSheetModal(for: settings.window) { [weak self] response in
                if let settingsAction, response == .alertFirstButtonReturn { _ = self?.perform(settingsAction) }
            }
            return
        }
        let message = NSTextField(wrappingLabelWithString: "\(title). \(detail)")
        message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        mediaNotice.addArrangedSubview(message)
        if let settingsAction {
            mediaNotice.addArrangedSubview(NSButton(title: "Open System Settings", target: self,
                                                         action: settingsAction))
        }
        mediaNotice.addArrangedSubview(NSButton(title: "Dismiss", target: self,
                                                     action: #selector(dismissMediaNotice)))
        mediaNoticeHeight.constant = 56
        mediaNotice.isHidden = false
    }

    @objc private func dismissMediaNotice() {
        guard !mediaNotice.isHidden else { return }
        mediaNotice.isHidden = true
        for view in mediaNotice.arrangedSubviews { view.removeFromSuperview() }
        mediaNoticeHeight.constant = 0
    }

    @objc private func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openCameraSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Keep Edit → Paste on the normal responder chain so local text fields own their edits.
final class WorkspaceContentView: NSView, NSUserInterfaceValidations {
    weak var mediaBanner: NSButton?
    var focusedGuest: (() -> DesktopInputTarget?)?
    var onPaste: ((DesktopInputTarget) -> Void)?
    override var acceptsFirstResponder: Bool { true }

    @objc func paste(_ sender: Any?) {
        if let target = focusedGuest?() { onPaste?(target) }
    }

    func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        item.action == #selector(paste(_:)) && focusedGuest?() != nil
    }
}

extension NativeWorkspace {
    private func available(_ key: String, _ modifiers: Set<String> = ["cmd"]) -> String {
        let reserved = [config.window.zoomHotkey, config.window.macHotkey]
        return reserved.contains { $0.key == key && $0.modifiers == modifiers } ? "" : key
    }

    private func installMenus() {
        let main = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let item = NSMenuItem()
            main.addItem(item)
            let menu = NSMenu(title: title)
            item.submenu = menu
            return menu
        }
        let app = submenu("Sheprdr")
        app.addItem(withTitle: "About Sheprdr", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Sheprdr", action: #selector(NSApplication.terminate(_:)), keyEquivalent: available("q"))
        let edit = submenu("Edit")
        for (label, action, key) in [("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"),
                                      ("Select All", "selectAll:", "a")] {
            edit.addItem(withTitle: label, action: Selector(action), keyEquivalent: key)
        }
        let view = submenu("View")
        view.addItem(withTitle: "Command Palette…", action: #selector(showPalette), keyEquivalent: available("k")).target = self
        for (index, mode) in GuestGridLayout.Mode.allCases.enumerated() {
            let item = view.addItem(withTitle: mode.rawValue, action: #selector(changeLayout(_:)),
                                    keyEquivalent: available(["g", "h", "s"][index], ["ctrl", "cmd"]))
            item.keyEquivalentModifierMask = [.control, .command]
            item.tag = index
            item.target = self
        }
        let popOut = view.addItem(withTitle: "Pop Out / Snap Back", action: #selector(popOutSelection),
                                  keyEquivalent: available("p", ["ctrl", "cmd"]))
        popOut.target = self
        popOut.keyEquivalentModifierMask = [.control, .command]
        view.addItem(withTitle: "Reconnect All", action: #selector(reconnectAll), keyEquivalent: "").target = self
        view.addItem(withTitle: "Disconnect All", action: #selector(disconnectAll), keyEquivalent: "").target = self
        view.addItem(withTitle: "Broadcast Mode…", action: #selector(chooseBroadcast), keyEquivalent: "").target = self
        let auto = view.addItem(withTitle: "Auto-Reconnect", action: #selector(toggleReconnect), keyEquivalent: "")
        auto.target = self
        auto.state = config.window.autoReconnect == false ? .off : .on
        let audio = view.addItem(withTitle: "Audio Follows Focus", action: #selector(toggleFollowAudio), keyEquivalent: "")
        audio.target = self
        audio.state = config.window.followFocusAudio == true ? .on : .off
        view.addItem(.separator())
        let numbers = view.addItem(withTitle: Self.numberPreference, action: #selector(toggleNumbers), keyEquivalent: "")
        numbers.target = self
        numbers.state = config.window.numberShortcuts ? .on : .off
        for number in 1...9 {
            let item = view.addItem(withTitle: "Focus Desktop \(number)", action: #selector(focusNumber(_:)),
                                    keyEquivalent: config.window.numberShortcuts ? available(String(number)) : "")
            item.tag = number - 1
            item.target = self
        }
        view.addItem(.separator())
        view.addItem(withTitle: "Toggle Sidebar", action: #selector(toggleSidebar), keyEquivalent: "").target = self
        let full = view.addItem(withTitle: "Toggle Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)),
                                keyEquivalent: available("f", ["ctrl", "cmd"]))
        full.target = window
        full.keyEquivalentModifierMask = [.control, .command]
        for (label, action, hotkey) in [("Overview / Zoom", #selector(toggleZoom), config.window.zoomHotkey),
                                       ("Return to Mac", #selector(returnToMac), config.window.macHotkey)] {
            let named = ["enter": "\r", "escape": "\u{1B}", "space": " ", "tab": "\t", "left": "\u{F702}",
                         "right": "\u{F703}", "up": "\u{F700}", "down": "\u{F701}", "delete": "\u{F728}", "backspace": "\u{8}"]
            let item = view.addItem(withTitle: label, action: action, keyEquivalent: named[hotkey.key] ?? hotkey.key)
            item.target = self
            let masks: [String: NSEvent.ModifierFlags] = ["cmd": .command, "ctrl": .control, "opt": .option, "shift": .shift]
            item.keyEquivalentModifierMask = hotkey.modifiers.reduce(into: NSEvent.ModifierFlags()) { result, modifier in
                if let mask = masks[modifier] { result.insert(mask) }
            }
        }
        let help = submenu("Help")
        help.addItem(withTitle: "Sheprdr Help", action: #selector(showHelp), keyEquivalent: "").target = self
        help.addItem(withTitle: "Clipboard Help", action: #selector(showClipboardHelp), keyEquivalent: "").target = self
        NSApp.mainMenu = main
        NSApp.helpMenu = help
    }

    @objc private func showClipboardHelp() {
        clearInput()
        settings.showClipboard()
    }

    @objc private func showHelp() {
        clearInput()
        let alert = NSAlert()
        alert.messageText = "Sheprdr Help"
        alert.informativeText = """
        Click a connected guest or its Focus button to send keyboard and pointer input there.
        Overview / Zoom (\(config.window.zoomHotkey.displayString)) expands the selected desktop.
        Return to Mac (\(config.window.macHotkey.displayString)) minimizes the workspace. Restore it from the Dock and click Focus to resume typing.
        Use View → Command Palette to find a host or change layout. Choose Pin for Split on two tile headers to compare them.
        Remove disconnects a desktop and keeps it hidden across launches. Use Add Back in the sidebar to restore it.
        Open Settings to set up VMs, test a connection, or edit keybindings. Shift–Control–Option–Q detaches a focused Moonlight stream.
        """
        _ = presentAlert(alert)
    }
}
#endif
