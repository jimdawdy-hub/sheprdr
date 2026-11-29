import AppKit
import ApplicationServices

private enum TrialError: LocalizedError {
    case usage
    case invalidRoster
    case accessibility
    case cannotInspect
    case missing
    case ambiguous
    case cannotRaise

    var errorDescription: String? {
        switch self {
        case .usage:
            return "Usage: SheprdrCompanion roster.json | --list-windows"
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
    static let bundleIDs = ["com.thincast.rdc.app", "com.moonlight-stream.Moonlight"]

    let id: CompanionWindowID
    let application: NSRunningApplication
    let applicationElement: AXUIElement
    let element: AXUIElement

    static func list(bundleIDs: [String] = bundleIDs) throws -> [ClientWindow] {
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

@MainActor
private final class TrialShell: NSObject, NSApplicationDelegate {
    private let entries: [CompanionTrialEntry]
    private let status = NSTextField(wrappingLabelWithString: "")
    private var window: NSWindow?
    private var selection = UUID()

    init(entries: [CompanionTrialEntry]) {
        self.entries = entries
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
        for (index, entry) in entries.enumerated() {
            let button = NSButton(title: entry.name, target: self, action: #selector(selectEntry(_:)))
            button.tag = index
            stack.addArrangedSubview(button)
        }
        status.stringValue = "Select a roster entry to open its desktop."
        stack.addArrangedSubview(status)
        status.widthAnchor.constraint(equalToConstant: 350).isActive = true

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: stack.fittingSize),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Sheprdr Focus Trial"
        window.contentView = stack
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    @objc private func selectEntry(_ sender: NSButton) {
        let entry = entries[sender.tag]
        selection = UUID()
        let attempt = selection
        do {
            let target = try ClientWindow.select(entry.window)
            status.stringValue = "Checking window focus…"
            verifyFocus(target, name: entry.name, attempt: attempt, retries: 10)
        } catch {
            status.stringValue = error.localizedDescription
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

@main
private enum CompanionTrial {
    @MainActor
    static func main() {
        do {
            try run()
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    @MainActor
    private static func run() throws {
        guard CommandLine.arguments.count == 2 else { throw TrialError.usage }
        let argument = CommandLine.arguments[1]
        if argument == "--list-windows" {
            let windows = try ClientWindow.list()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(windows.map(\.id))
            FileHandle.standardOutput.write(data + Data([10]))
            return
        }

        let data = try Data(contentsOf: URL(fileURLWithPath: argument))
        let entries = try JSONDecoder().decode([CompanionTrialEntry].self, from: data)
        guard !entries.isEmpty, entries.allSatisfy({
            !$0.name.isEmpty && !$0.window.title.isEmpty && ClientWindow.bundleIDs.contains($0.window.bundleID)
        }) else { throw TrialError.invalidRoster }

        let app = NSApplication.shared
        let shell = TrialShell(entries: entries)
        app.setActivationPolicy(.regular)
        app.delegate = shell
        withExtendedLifetime(shell) { app.run() }
    }
}
