#if canImport(CSheprdrRDP)
import AppKit
import SystemConfiguration

@MainActor
final class WorkspaceSidebar: NSStackView, NSTextFieldDelegate {
    var onBeginAddressEditing: (() -> Void)?
    var states: [String: String] = [:]
    var onHost: ((String) -> Void)?
    var onOpenWorkspace: ((String?) -> Void)?
    var onSaveWorkspace: (() -> Void)?
    var onDeleteWorkspace: ((String) -> Void)?
    var onInspectMesh: ((NSButton) -> Void)?
    private let health = NSButton()
    private lazy var meshHeader = NSStackView(views: [NSTextField(labelWithString: "Cotal Mesh"), NSView(), health])
    private let rows = NSStackView()
    private let address = NSTextField()
    private let identity = NSTextField(wrappingLabelWithString: "")
    let add = NSButton(title: "Add VM", target: nil, action: nil)
    let settings = NSButton(image: NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Settings")!,
                            target: nil, action: nil)
    let returnToMac = NSButton(title: "Return to Mac", target: nil, action: nil)
    var typedAddress: String { address.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        edgeInsets = NSEdgeInsets(top: 12, left: 10, bottom: 10, right: 10)
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedWhite: 0.115, alpha: 1).cgColor
        let title = NSTextField(labelWithString: "Hosts & Workspaces")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        addArrangedSubview(title)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        // A scroll bar that comes and goes leaves rows laid out at the old width, under the bar.
        scroll.autohidesScrollers = false
        scroll.drawsBackground = false
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 4
        let document = FlippedSidebarDocument()
        scroll.documentView = document
        document.addSubview(rows)
        document.translatesAutoresizingMaskIntoConstraints = false
        rows.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            rows.topAnchor.constraint(equalTo: document.topAnchor),
            rows.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            rows.bottomAnchor.constraint(equalTo: document.bottomAnchor)
        ])
        stretch(scroll)
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        let divider = NSBox()
        divider.boxType = .separator
        stretch(divider)
        address.delegate = self
        address.bezelStyle = .roundedBezel
        address.placeholderString = "IP or hostname"
        address.setAccessibilityLabel("VM address")
        add.controlSize = .small
        add.setAccessibilityLabel("Add VM")
        address.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stretch(NSStackView(views: [address, add]))
        styleRow(returnToMac, image: "arrow.turn.up.left")
        settings.title = "Settings"
        settings.toolTip = "Settings"
        settings.setAccessibilityLabel("Settings")
        settings.bezelStyle = .accessoryBarAction
        settings.imagePosition = .imageOnly
        stretch(NSStackView(views: [returnToMac, NSView(), settings]))
        identity.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        identity.textColor = .secondaryLabelColor
        identity.maximumNumberOfLines = 3
        stretch(identity)
        refreshIdentity()
    }

    required init?(coder: NSCoder) { return nil }

    func controlTextDidBeginEditing(_ notification: Notification) { onBeginAddressEditing?() }

    func wireAddress(target: AnyObject, action: Selector) {
        address.target = target
        address.action = action
        add.target = target
        add.action = action
    }

    func refreshIdentity() {
        let addresses = DesktopDiscovery.localAddresses().filter {
            !$0.hasPrefix("fe80:") && !$0.hasPrefix("169.254.")
        }
        let network = SCDynamicStoreCreate(nil, "Sheprdr" as CFString, nil, nil)
        let primary = SCDynamicStoreCopyValue(network, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        var ip: String?
        if let service = primary?["PrimaryService"] as? String,
           let serviceInfo = SCDynamicStoreCopyValue(network, "State:/Network/Service/\(service)/IPv4" as CFString) as? [String: Any] {
            ip = (serviceInfo["Addresses"] as? [String])?.first
        }
        let name = SCDynamicStoreCopyComputerName(nil, nil) as String? ?? ProcessInfo.processInfo.hostName
        ip = DiscoveryInterfaces.preferredAddress(primary: ip, addresses: addresses)
        identity.stringValue = "\(name)\n\(NSUserName()) · \(ip ?? "Offline")"
        identity.toolTip = ([name, NSUserName()] + addresses).joined(separator: "\n")
    }

    private func stretch(_ view: NSView) {
        addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: widthAnchor, constant: -20).isActive = true
    }

    private func addRow(_ view: NSView) {
        rows.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
    }

    private func heading(_ title: String, accessory: NSView? = nil) {
        if let last = rows.arrangedSubviews.last { rows.setCustomSpacing(12, after: last) }
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        if let accessory {
            let row = NSStackView(views: [label, NSView(), accessory])
            row.alignment = .centerY
            addRow(row)
        } else {
            addRow(label)
        }
    }

    private func rowButton(_ title: String, image: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        styleRow(button, image: image)
        return button
    }

    private func styleRow(_ button: NSButton, image: String) {
        button.bezelStyle = .accessoryBarAction
        button.showsBorderOnlyWhileMouseInside = true
        button.alignment = .left
        button.image = NSImage(systemSymbolName: image, accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.cell?.lineBreakMode = .byTruncatingTail
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    @objc private func openHost(_ sender: NSButton) {
        if let id = sender.identifier?.rawValue { onHost?(id) }
    }

    @objc private func openAllHosts() { onOpenWorkspace?(nil) }
    @objc private func openWorkspace(_ sender: NSButton) { onOpenWorkspace?(sender.title) }
    @objc private func saveWorkspace() { onSaveWorkspace?() }
    @objc private func inspectMesh() { onInspectMesh?(health) }
    @objc private func deleteWorkspace(_ sender: NSMenuItem) {
        if let name = sender.representedObject as? String { onDeleteWorkspace?(name) }
    }

    private func addWorkspaces(_ config: WorkspaceConfig) {
        let save = NSButton(title: "", target: self, action: #selector(saveWorkspace))
        save.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        save.imagePosition = .imageOnly
        save.bezelStyle = .accessoryBarAction
        save.toolTip = "Save Current Workspace"
        save.setAccessibilityLabel("Save Current Workspace")
        heading("Workspaces", accessory: save)
        addRow(rowButton("All Hosts", image: "square.grid.2x2", action: #selector(openAllHosts)))
        for name in config.workspaces.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            let button = rowButton(name, image: "rectangle.3.group", action: #selector(openWorkspace(_:)))
            button.toolTip = name
            let menu = NSMenu()
            let delete = menu.addItem(withTitle: "Delete Workspace", action: #selector(deleteWorkspace(_:)), keyEquivalent: "")
            delete.representedObject = name
            delete.target = self
            button.menu = menu
            addRow(button)
        }
    }

    private func hostRow(_ tile: WorkspaceConfig.Tile, restore: NSButton?) -> NSStackView {
        let state = restore != nil ? "Hidden" : states[tile.id] ?? "Offline"
        let name = rowButton(tile.label, image: "desktopcomputer", action: #selector(openHost(_:)))
        name.identifier = .init(tile.id)
        name.toolTip = "\(tile.label) · \(state)\n\(tile.host ?? "")"
        name.setAccessibilityLabel("\(tile.label), \(state)")
        let detail: NSView
        if let restore {
            name.isEnabled = false
            restore.setAccessibilityLabel("Add back " + tile.label)
            detail = restore
        } else if state == "Offline" {
            let connect = NSButton(title: "Connect", target: self, action: #selector(openHost(_:)))
            connect.identifier = name.identifier
            connect.setAccessibilityLabel("Connect to " + tile.label)
            detail = connect
        } else {
            let badge = NSTextField(labelWithString: state)
            badge.font = .systemFont(ofSize: 10, weight: .medium)
            badge.textColor = state == "Connected" ? .systemGreen : .systemOrange
            detail = badge
        }
        if let button = detail as? NSButton {
            button.controlSize = .small
            button.bezelStyle = .accessoryBarAction
        }
        detail.setContentHuggingPriority(.required, for: .horizontal)
        let row = NSStackView(views: [name, detail])
        row.spacing = 4
        row.alignment = .centerY
        return row
    }

    func render(config: WorkspaceConfig, roster: CotalRoster, removed: Set<String>,
                makeButton: (String, String, Bool) -> NSButton) {
        for view in rows.arrangedSubviews { view.removeFromSuperview() }
        addWorkspaces(config)
        heading("Hosts")
        let order = Dictionary(uniqueKeysWithValues: zip(config.desktopOrder, config.desktopOrder.indices))
        let hosts = config.tiles.filter { $0.kind != .macAnchor }.sorted {
            order[$0.id, default: .max] < order[$1.id, default: .max]
        }
        for tile in hosts {
            let restore = removed.contains(tile.id) ? makeButton("Add Back", tile.id, true) : nil
            addRow(hostRow(tile, restore: restore))
        }
        guard config.cotal.enabled else {
            meshHeader.removeFromSuperview()
            return
        }
        updateHealth(roster.health)
        heading("Agents")
        if roster.agents.isEmpty {
            let message = roster.availability == .current ? "No agents in this space" : "Waiting for the roster…"
            addRow(NSTextField(labelWithString: message))
        }
        let groups = CotalRosterCards.groups(config: config, roster: roster)
        for (tile, agents) in zip(config.tiles, groups) where !agents.isEmpty {
            let assigned = agents.filter { !$0.unmapped }
            if !assigned.isEmpty { heading(tile.label) }
            for agent in assigned {
                let caption = "\(agent.name) · \(agent.status)"
                let button = makeButton(caption, tile.id, false)
                styleRow(button, image: "person.fill")
                button.isEnabled = roster.availability == .current
                button.toolTip = [caption, tile.label, agent.activity].compactMap { $0 }.joined(separator: "\n")
                addRow(button)
            }
            let unassigned = agents.filter(\.unmapped)
            if !unassigned.isEmpty { heading("Unassigned") }
            for agent in unassigned {
                let label = NSTextField(labelWithString: "\(agent.name) · \(agent.status)")
                label.lineBreakMode = .byTruncatingTail
                label.toolTip = [label.stringValue, agent.activity].compactMap { $0 }.joined(separator: "\n")
                addRow(label)
            }
        }
    }

    private func updateHealth(_ state: CotalRoster.Health) {
        if meshHeader.superview == nil {
            health.target = self
            health.action = #selector(inspectMesh)
            health.bezelStyle = .accessoryBarAction
            health.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
            health.imagePosition = .imageLeading
            health.font = .systemFont(ofSize: 11, weight: .medium)
            meshHeader.alignment = .centerY
            meshHeader.spacing = 3
            insertArrangedSubview(meshHeader, at: 1)
            meshHeader.widthAnchor.constraint(equalTo: widthAnchor, constant: -20).isActive = true
        }
        let color: NSColor
        switch state {
        case .connecting: color = .secondaryLabelColor
        case .healthy: color = .systemGreen
        case .degraded: color = .systemYellow
        case .disconnected: color = .systemRed
        }
        health.title = state.rawValue
        health.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 8, weight: .regular)
            .applying(.init(paletteColors: [color]))
        health.toolTip = "Open Mesh Inspector"
        health.setAccessibilityLabel("Open Mesh Inspector, \(state.rawValue)")
    }
}

private final class FlippedSidebarDocument: NSView {
    override var isFlipped: Bool { true }
}
#endif
