import AppKit
import ApplicationServices

private enum TrialError: LocalizedError {
    case invalidRoster
    case accessibility
    case cannotInspect
    case missing
    case ambiguous
    case cannotRaise

    var errorDescription: String? {
        switch self {
        case .invalidRoster:
            return "Use at least one named roster entry with an exact title and a supported client bundle ID."
        case .accessibility:
            return "Run this trial from a Mac session that has granted Accessibility access."
        case .cannotInspect:
            return "The client did not provide its window list. Try again once it responds."
        case .missing:
            return "The configured window is unavailable. Open the session and try again."
        case .ambiguous:
            return "More than one client window has this title. Choose a unique session title."
        case .cannotRaise:
            return "macOS could not select the configured window."
        }
    }
}

private struct ClientWindow {
    let id: CompanionWindowID
    let application: NSRunningApplication
    let applicationElement: AXUIElement
    let element: AXUIElement

    static func list(bundleIDs: [String] = CompanionClientBundles.all) throws -> [ClientWindow] {
        guard AXIsProcessTrusted() else { throw TrialError.accessibility }

        var result: [ClientWindow] = []
        for bundleID in bundleIDs {
            let applications = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            for application in applications where !application.isTerminated {
                let appElement = AXUIElementCreateApplication(application.processIdentifier)
                AXUIElementSetMessagingTimeout(appElement, 0.25)
                var value: CFTypeRef?
                let status = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value)
                if status == .noValue { continue }
                guard status == .success, let windows = value as? [AXUIElement] else {
                    throw TrialError.cannotInspect
                }
                for window in windows {
                    var titleValue: CFTypeRef?
                    let status = AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleValue)
                    if status == .noValue || status == .attributeUnsupported { continue }
                    guard status == .success, let title = titleValue as? String else {
                        throw TrialError.cannotInspect
                    }
                    result.append(ClientWindow(
                        id: CompanionWindowID(bundleID: bundleID, title: title),
                        application: application,
                        applicationElement: appElement,
                        element: window
                    ))
                }
            }
        }
        return result
    }

    @MainActor
    static func select(_ id: CompanionWindowID) throws -> ClientWindow {
        let windows = try list(bundleIDs: [id.bundleID])
        switch id.match(in: windows.map(\.id)) {
        case .missing:
            throw TrialError.missing
        case .ambiguous:
            throw TrialError.ambiguous
        case let .unique(index):
            let window = windows[index]
            try window.raise()
            return window
        }
    }

    @MainActor
    private func raise() throws {
        var currentTitle: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &currentTitle) == .success,
              currentTitle as? String == id.title else {
            throw TrialError.missing
        }

        AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
        guard AXUIElementPerformAction(element, kAXRaiseAction as CFString) == .success,
              isWindowAttribute(kAXMainWindowAttribute) || isWindowAttribute(kAXFocusedWindowAttribute) else {
            throw TrialError.cannotRaise
        }
        NSApp.yieldActivation(to: application)
        guard application.activate(options: []) else { throw TrialError.cannotRaise }
    }

    var isFocused: Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier
            && isWindowAttribute(kAXFocusedWindowAttribute)
    }

    private func isWindowAttribute(_ attribute: String) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(applicationElement, attribute as CFString, &value) == .success,
              let value else { return false }
        return CFEqual(value, element)
    }
}

private final class WorkspaceDocumentView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
final class TrialShell: NSObject, NSApplicationDelegate {
    private let titleText: String
    private let prompt: String
    private let actions: [(title: String, action: CompanionWorkspaceAction)]
    private let workspace: WorkspaceConfig?
    private let status = NSTextField(wrappingLabelWithString: "")
    private let rosterStatus = NSTextField(wrappingLabelWithString: "Connecting to Cotal…")
    private var rosterGroups: [NSStackView] = []
    private var rosterStream: CotalRosterStream?
    private var watch: CotalWatch?
    private var window: NSWindow?
    private var selection = UUID()

    init(
        windowTitle: String,
        prompt: String,
        actions: [(title: String, action: CompanionWorkspaceAction)],
        workspace: WorkspaceConfig? = nil
    ) {
        self.titleText = windowTitle
        self.prompt = prompt
        self.actions = actions
        self.workspace = workspace
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Sheprdr", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let item = NSMenuItem()
        item.submenu = appMenu
        menu.addItem(item)
        NSApp.mainMenu = menu

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        status.stringValue = prompt
        status.widthAnchor.constraint(equalToConstant: 350).isActive = true
        let showRoster = workspace?.cotal.enabled == true
        if workspace != nil { stack.addArrangedSubview(status) }
        if showRoster { stack.addArrangedSubview(rosterStatus) }
        for (index, row) in actions.enumerated() {
            let button = NSButton(title: row.title, target: self, action: #selector(selectRow(_:)))
            button.tag = index
            stack.addArrangedSubview(button)
            if showRoster {
                let group = NSStackView()
                group.orientation = .vertical
                group.alignment = .leading
                group.spacing = 4
                group.edgeInsets = NSEdgeInsets(top: 0, left: 16, bottom: 0, right: 0)
                group.isHidden = true
                rosterGroups.append(group)
                stack.addArrangedSubview(group)
            }
        }
        if workspace == nil { stack.addArrangedSubview(status) }

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: workspace == nil ? stack.fittingSize : NSSize(width: 460, height: 360)),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = titleText
        window.contentView = workspace == nil ? stack : scrollingContent(stack)
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        if showRoster, let workspace { startRoster(workspace.cotal) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) { watch?.stop() }

    private func scrollingContent(_ stack: NSStackView) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let document = WorkspaceDocumentView()
        scroll.documentView = document
        document.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ])
        return scroll
    }

    private func startRoster(_ config: WorkspaceConfig.Cotal) {
        rosterStream = CotalRosterStream(space: config.space)
        let watch = CotalWatch(executable: config.executable, space: config.space, onOutput: { [weak self] bytes in
            self?.receiveRoster(bytes)
        }, onUnavailable: { [weak self] in
            self?.rosterUnavailable()
        })
        self.watch = watch
        watch.start()
    }

    private func receiveRoster(_ bytes: Data) {
        let previous = rosterStream?.roster
        rosterStream?.append(bytes)
        guard let roster = rosterStream?.roster else { return }
        if roster.availability == .current { watch?.receivedConnectedSnapshot() }
        if roster != previous { renderRoster(roster) }
    }

    private func rosterUnavailable() {
        let previous = rosterStream?.roster
        rosterStream?.disconnected()
        if let roster = rosterStream?.roster, roster != previous { renderRoster(roster) }
    }

    private func renderRoster(_ roster: CotalRoster) {
        guard let workspace else { return }
        switch roster.availability {
        case .loading: rosterStatus.stringValue = "Connecting to Cotal…"
        case .current: rosterStatus.stringValue = roster.agents.isEmpty ? "Cotal roster is empty." : ""
        case .stale: rosterStatus.stringValue = roster.agents.isEmpty ? "Cotal roster unavailable." : "Cotal roster is stale."
        }
        rosterStatus.isHidden = rosterStatus.stringValue.isEmpty

        let groups = CotalRosterCards.groups(config: workspace, roster: roster)
        for (index, (stack, cards)) in zip(rosterGroups, groups).enumerated() {
            for view in stack.arrangedSubviews {
                stack.removeArrangedSubview(view)
                view.removeFromSuperview()
            }
            stack.isHidden = cards.isEmpty
            for card in cards where !card.unmapped {
                addCard(card, to: stack, tileIndex: index, enabled: roster.availability == .current)
            }
            let unmapped = cards.filter(\.unmapped)
            if !unmapped.isEmpty {
                stack.addArrangedSubview(NSTextField(labelWithString: "Unmapped agents"))
                for card in unmapped {
                    addCard(card, to: stack, tileIndex: index, enabled: roster.availability == .current)
                }
            }
        }
    }

    private func addCard(_ card: CotalRosterCard, to stack: NSStackView, tileIndex: Int, enabled: Bool) {
        let button = NSButton(title: "\(card.name) · \(card.status)", target: self, action: #selector(selectRow(_:)))
        button.tag = tileIndex
        button.isEnabled = enabled
        button.cell?.lineBreakMode = .byTruncatingTail
        stack.addArrangedSubview(button)
        button.widthAnchor.constraint(lessThanOrEqualToConstant: 385).isActive = true
        if let activity = card.activity {
            let label = NSTextField(wrappingLabelWithString: activity)
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.maximumNumberOfLines = 2
            stack.addArrangedSubview(label)
            label.widthAnchor.constraint(lessThanOrEqualToConstant: 385).isActive = true
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        selection = UUID()
    }

    @objc private func selectRow(_ sender: NSButton) {
        selection = UUID()
        let attempt = selection
        let row = actions[sender.tag]

        switch row.action {
        case .macAnchor:
            status.stringValue = "Mac selected."
            NSApp.activate()

        case let .raise(windowID):
            do {
                let target = try ClientWindow.select(windowID)
                status.stringValue = "Checking window focus…"
                verifyFocus(target, name: row.title, attempt: attempt, retries: 10)
            } catch {
                status.stringValue = error.localizedDescription
            }

        case let .needsTitle(name):
            status.stringValue = "Open the client, then use --list-windows to set window_title for \(name)."

        case let .unsupported(tileID, kind):
            status.stringValue = CompanionLaunchError.unsupportedClientBundle(
                tileID: tileID, kind: kind).localizedDescription
        }
    }

    private func verifyFocus(_ target: ClientWindow, name: String, attempt: UUID, retries: Int) {
        guard selection == attempt else { return }
        if target.isFocused {
            status.stringValue = "Raised \(name)."
        } else if retries > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(50)) { [weak self] in
                self?.verifyFocus(target, name: name, attempt: attempt, retries: retries - 1)
            }
        } else {
            status.stringValue = "Could not confirm window focus for \(name)."
        }
    }
}

private func companionTiles(from config: WorkspaceConfig) -> [CompanionWorkspaceTile] {
    config.tiles.map { tile in
        CompanionWorkspaceTile(
            id: tile.id, label: tile.label, kind: tile.kind.rawValue, windowTitle: tile.windowTitle)
    }
}

@main
private enum CompanionTrial {
    private static var bundledNative: Bool {
        Bundle.main.object(forInfoDictionaryKey: "SheprdrDefaultNative") as? Bool == true
    }

    @MainActor
    static func main() {
        do {
            try run()
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            if bundledNative && CommandLine.arguments.count == 1 {
                let app = NSApplication.shared
                app.setActivationPolicy(.regular)
                app.activate()
                NSAlert(error: error).runModal()
            }
            exit(EXIT_FAILURE)
        }
    }

    @MainActor
    private static func run() throws {
        let shell: NSApplicationDelegate
        switch CompanionLaunchPlan.resolve(arguments: CommandLine.arguments, nativeByDefault: bundledNative) {
        case .usageError:
            throw CompanionLaunchError.usage

        case .listWindows:
            let windows = try ClientWindow.list()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(windows.map(\.id))
            FileHandle.standardOutput.write(data + Data([10]))
            return

        case let .checkConfig(path):
            let data = try CompanionConfigLoader.loadConfigData(path: path, homePath: NSHomeDirectory())
            let report = try CompanionConfigCheck.json(
                path: path, tiles: companionTiles(from: try WorkspaceConfig.load(data)))
            FileHandle.standardOutput.write(report + Data([10]))
            return

        case let .launchRoster(path):
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let entries = try JSONDecoder().decode([CompanionTrialEntry].self, from: data)
            guard !entries.isEmpty, entries.allSatisfy({
                !$0.name.isEmpty && !$0.window.title.isEmpty && CompanionClientBundles.isSupported($0.window.bundleID)
            }) else { throw TrialError.invalidRoster }
            shell = TrialShell(
                windowTitle: "Sheprdr Focus Trial",
                prompt: "Select a roster entry to open its desktop.",
                actions: entries.map { ($0.name, .raise($0.window)) }
            )

        case let .launchConfig(path):
            let data = try CompanionConfigLoader.loadConfigData(path: path, homePath: NSHomeDirectory())
            let config = try WorkspaceConfig.load(data)
            let tiles = companionTiles(from: config)
            guard !tiles.isEmpty else { throw CompanionLaunchError.invalidConfig }
            shell = TrialShell(
                windowTitle: "Sheprdr Workspaces",
                prompt: "Select a workspace.",
                actions: CompanionWorkspaceActions.forTiles(tiles),
                workspace: config
            )

        case let .launchNative(path):
            #if canImport(CSheprdrRDP)
            let url = path.map { URL(fileURLWithPath: CompanionConfigLoader.expand(path: $0, homePath: NSHomeDirectory())) }
                ?? CompanionConfigLoader.defaultConfigURL(homePath: NSHomeDirectory())
            do {
                shell = try NativeWorkspace(store: WorkspaceSettingsStore(url: url, allowMissing: path == nil))
            } catch {
                throw NSError(domain: "Sheprdr", code: 1, userInfo: [NSLocalizedDescriptionKey:
                    "Could not open " + url.path + ". Repair the configuration and reopen Sheprdr. " + error.localizedDescription])
            }
            #else
            throw CompanionLaunchError.nativeUnavailable
            #endif
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.delegate = shell
        withExtendedLifetime(shell) { app.run() }
    }
}
