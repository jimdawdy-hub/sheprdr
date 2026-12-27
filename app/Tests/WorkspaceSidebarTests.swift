#if canImport(CSheprdrRDP)
import AppKit
import Testing
@testable import SheprdrCompanion

@MainActor @Suite(.serialized)
struct WorkspaceSidebarTests {
    private func config(enabled: Bool = false, extra: String = "") throws -> WorkspaceConfig {
        let source = WorkspaceSettingsStore.starter
            .replacingOccurrences(of: "enabled = false", with: "enabled = \(enabled)")
            .replacingOccurrences(of: "[cotal.agent_tiles]", with: "[cotal.agent_tiles]\nagent-demo = 'desk'")
            .replacingOccurrences(of: "~/.local/bin/cotal", with: "/usr/bin/false") + """

        [[tiles]]
        id = "desk"
        kind = "rdp"
        label = "Build server"
        host = "desk.test"
        port = 3389
        width = 1280
        height = 800
        """
        return try WorkspaceConfig.load(Data((source + "\n" + extra).utf8))
    }

    private func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }

    private var roster: CotalRoster {
        CotalRoster(connected: true, availability: .current, agents: [
            .init(id: "a", name: "agent-demo", reportedStatus: "Idle", activity: nil)
        ])
    }

    @Test func disabledSidebarShowsHostsAndWorkspacesWithoutMeshChrome() throws {
        _ = NSApplication.shared
        let sidebar = WorkspaceSidebar()
        sidebar.render(config: try config(), roster: roster, removed: []) { title, _, _ in
            NSButton(title: title, target: nil, action: nil)
        }
        let views = descendants(sidebar)
        let captions = views.compactMap { ($0 as? NSTextField)?.stringValue ?? ($0 as? NSButton)?.title }
        #expect(captions.contains("Workspaces"))
        #expect(captions.contains("Hosts"))
        #expect(captions.contains("Build server"))
        #expect(!captions.contains { $0.contains("Cotal") || $0.contains("Healthy") || $0.contains("agent-demo") })
        #expect(!captions.contains("Agents"))
    }

    @Test func hostRowsConnectOrFocusAndKeepHiddenHostsRestorable() throws {
        _ = NSApplication.shared
        let sidebar = WorkspaceSidebar()
        let profile = try config()
        var selected: [String] = []
        sidebar.onHost = { selected.append($0) }
        for state in ["Offline", "Connecting", "Connected"] {
            sidebar.states = ["desk": state]
            sidebar.render(config: profile, roster: roster, removed: []) { title, _, _ in
                NSButton(title: title, target: nil, action: nil)
            }
            let buttons = descendants(sidebar).compactMap { $0 as? NSButton }
            let host = try #require(buttons.first { $0.title == "Build server" })
            #expect(host.toolTip?.contains(state) == true)
            host.performClick(nil)
            if state == "Offline" {
                let connect = try #require(buttons.first { $0.title == "Connect" })
                connect.performClick(nil)
            }
        }
        #expect(selected == ["desk", "desk", "desk", "desk"])
        sidebar.render(config: profile, roster: roster, removed: ["desk"]) { title, id, restoring in
            #expect(id == "desk" && restoring)
            return NSButton(title: title, target: nil, action: nil)
        }
        let buttons = descendants(sidebar).compactMap { $0 as? NSButton }
        #expect(buttons.contains { $0.title == "Add Back" && $0.isEnabled })
        #expect(!buttons.contains { $0.title == "Connect" })
    }

    @Test func workspaceRowsOpenSaveAndDeleteTheRequestedSelection() throws {
        _ = NSApplication.shared
        let sidebar = WorkspaceSidebar()
        let profile = try config(extra: """
        [workspaces]
        Zebra = ["desk"]
        "Alpha Lab" = ["desk"]
        """)
        var opened: [String?] = []
        var saved = false
        var deleted: String?
        sidebar.onOpenWorkspace = { opened.append($0) }
        sidebar.onSaveWorkspace = { saved = true }
        sidebar.onDeleteWorkspace = { deleted = $0 }
        sidebar.render(config: profile, roster: roster, removed: []) { title, _, _ in
            NSButton(title: title, target: nil, action: nil)
        }
        let buttons = descendants(sidebar).compactMap { $0 as? NSButton }
        let all = try #require(buttons.first { $0.title == "All Hosts" })
        let named = buttons.filter { profile.workspaces[$0.title] != nil }
        try #require(named.map(\.title) == ["Alpha Lab", "Zebra"])
        named[0].performClick(nil)
        all.performClick(nil)
        #expect(opened == ["Alpha Lab", nil])
        let save = try #require(buttons.first { $0.accessibilityLabel() == "Save Current Workspace" })
        save.performClick(nil)
        #expect(saved)
        let menu = try #require(named[1].menu)
        let index = menu.indexOfItem(withTitle: "Delete Workspace")
        try #require(index >= 0)
        menu.performActionForItem(at: index)
        #expect(deleted == "Zebra")
        #expect(all.menu == nil)
    }

    @Test func enabledMeshBadgeOpensInspectorAndDisablesStaleAgentRows() throws {
        _ = NSApplication.shared
        let sidebar = WorkspaceSidebar()
        let profile = try config(enabled: true)
        var inspected: NSButton?
        sidebar.onInspectMesh = { inspected = $0 }
        func render(_ model: CotalRoster, _ config: WorkspaceConfig) -> [NSButton] {
            sidebar.render(config: config, roster: model, removed: []) { title, id, restoring in
                #expect(id == "desk" && !restoring)
                return NSButton(title: title, target: nil, action: nil)
            }
            return descendants(sidebar).compactMap { $0 as? NSButton }
        }
        let live = render(roster, profile)
        let badge = try #require(live.first { $0.title == "Healthy" })
        badge.performClick(nil)
        #expect(inspected === badge)
        #expect(live.contains { $0.title == "agent-demo · Idle" && $0.isEnabled })
        var changed = roster
        changed.availability = .stale
        let stale = render(changed, profile)
        #expect(stale.contains { $0 === badge && $0.title == "Degraded" })
        #expect(stale.contains { $0.title == "agent-demo · Idle" && !$0.isEnabled })
        changed.connected = false
        #expect(render(changed, profile).contains { $0 === badge && $0.title == "Disconnected" })
        let off = render(roster, try config())
        #expect(!off.contains { $0 === badge || $0.title.contains("agent-demo") })
    }

    @Test func longNamesStayInsideTheNarrowNavigatorAndScrollAboveTheFooter() throws {
        _ = NSApplication.shared
        let sidebar = WorkspaceSidebar()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 224, height: 530),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = sidebar
        let name = String(repeating: "Wide ", count: 12)
        let spaces = (1...14).map { "\"\(name)\($0)\" = ['desk']" }.joined(separator: "\n")
        let profile = try config(enabled: true, extra: "[workspaces]\n" + spaces)
        var model = roster
        model.connected = false
        for enabled in [true, false, true] {
            let current = enabled ? profile : try config()
            sidebar.render(config: current, roster: model, removed: []) { title, _, _ in
                NSButton(title: title, target: nil, action: nil)
            }
            sidebar.layoutSubtreeIfNeeded()
            let views = descendants(sidebar)
            let scroll = try #require(views.compactMap { $0 as? NSScrollView }.first)
            let document = try #require(scroll.documentView)
            #expect(scroll.frame.height > 100)
            #expect(document.frame.width <= scroll.contentView.bounds.width)
            if enabled { #expect(document.frame.height > scroll.contentView.bounds.height) }
            for button in views.compactMap({ $0 as? NSButton }) {
                let box = sidebar.convert(button.bounds, from: button)
                #expect(box.width > 0 && box.minX >= 0 && box.maxX <= 224)
            }
            for button in [sidebar.settings, sidebar.add, sidebar.returnToMac] {
                let box = sidebar.convert(button.bounds, from: button)
                #expect(sidebar.bounds.contains(box) && !scroll.frame.intersects(box))
            }
        }
    }
}
#endif
