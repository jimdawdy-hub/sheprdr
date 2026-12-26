#if canImport(CSheprdrRDP)
import AppKit

@MainActor
final class WorkspaceMesh {
    var onChange: (() -> Void)?
    private var stream: CotalRosterStream?
    private var watch: CotalWatch?
    private var integration: WorkspaceConfig.Cotal?
    private var inspector: MeshInspector?
    var roster: CotalRoster { stream?.roster ?? CotalRoster() }

    deinit {
        if let watch {
            Task { @MainActor [inspector] in
                inspector?.close()
                watch.stop()
            }
        }
    }

    func configure(_ config: WorkspaceConfig.Cotal) {
        guard config.enabled else {
            guard integration != nil else { return }
            stop()
            onChange?()
            return
        }
        if let previous = integration, config.executable == previous.executable, config.space == previous.space {
            integration = config
            if config.agentTiles != previous.agentTiles { onChange?() }
            return
        }
        stop()
        integration = config
        stream = CotalRosterStream(space: config.space)
        let observer = CotalWatch(executable: config.executable, space: config.space, onOutput: { [weak self] bytes in
            guard let self else { return }
            let previous = roster
            stream?.append(bytes)
            if roster.availability == .current { watch?.receivedConnectedSnapshot() }
            if roster != previous { refresh() }
        }, onUnavailable: { [weak self] in
            guard let self else { return }
            stream?.disconnected(watch?.lastIssue)
            refresh()
        })
        watch = observer
        observer.start()
        if roster.availability == .loading { onChange?() }
    }

    func stop() {
        inspector?.close()
        inspector = nil
        watch?.stop()
        watch = nil
        stream = nil
        integration = nil
    }

    private func refresh() {
        guard let integration else { return }
        inspector?.update(roster: roster, space: integration.space)
        onChange?()
    }

    func inspect(relativeTo button: NSButton) {
        guard let integration else { return }
        let panel = inspector ?? MeshInspector()
        inspector = panel
        panel.show(roster: roster, space: integration.space, relativeTo: button) { [weak self] in
            guard let self, let current = self.integration else { return }
            self.stop()
            self.configure(current)
        }
    }

    func assignmentMenu(for tileID: String, assign: @escaping (String, String?) -> Void) -> NSMenuItem? {
        guard let integration, let watch else { return nil }
        let root = NSMenuItem(title: "Assign Agent to Tile", action: nil, keyEquivalent: "")
        let menu = NSMenu(title: root.title)
        root.submenu = menu
        var names = Set(integration.agentTiles.keys)
        if roster.availability == .current { names.formUnion(roster.agents.map(\.name)) }
        if names.isEmpty {
            menu.addItem(withTitle: "No agents available", action: nil, keyEquivalent: "").isEnabled = false
        }
        for name in names.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            let previous = integration.agentTiles[name]
            let title = CotalRosterCards.display(name) ?? "Unnamed agent"
            let choice = AgentChoice { [weak self, weak watch] in
                guard let self, let watch, self.watch === watch,
                      self.integration?.agentTiles[name] == previous else { return }
                assign(name, previous == tileID ? nil : tileID)
            }
            let item = menu.addItem(withTitle: title, action: #selector(AgentChoice.choose), keyEquivalent: "")
            item.state = previous == tileID ? .on : .off
            item.representedObject = choice
            item.target = choice
        }
        return root
    }
}

@MainActor
private final class AgentChoice: NSObject {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func choose() { action() }
}
#endif
