#if canImport(CSheprdrRDP)
import AppKit
import SystemConfiguration

@MainActor
final class WorkspaceSidebar: NSStackView, NSTextFieldDelegate {
    var onBeginAddressEditing: (() -> Void)?
    private let health = NSTextField(labelWithString: "")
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
        let title = NSTextField(labelWithString: "Cotal Mesh")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        addArrangedSubview(title)
        addArrangedSubview(health)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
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
        addArrangedSubview(returnToMac)
        address.delegate = self
        address.placeholderString = "IP or hostname"
        address.setAccessibilityLabel("VM address")
        add.setAccessibilityLabel("Add VM")
        address.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stretch(NSStackView(views: [address, add]))
        settings.title = "Settings"
        settings.imagePosition = .imageLeading
        addArrangedSubview(settings)
        identity.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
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

    func render(config: WorkspaceConfig, roster: CotalRoster, removed: Set<String>,
                makeButton: (String, String, Bool) -> NSButton) {
        let color: NSColor
        switch roster.health {
        case .connecting: color = .secondaryLabelColor
        case .healthy: color = .systemGreen
        case .degraded: color = .systemYellow
        case .disconnected: color = .systemRed
        }
        let healthLabel = NSMutableAttributedString(string: "●  " + roster.health.rawValue)
        healthLabel.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: 1))
        health.attributedStringValue = healthLabel
        health.toolTip = "Cotal mesh connection: " + roster.health.rawValue
        for view in rows.arrangedSubviews { view.removeFromSuperview() }
        let groups = CotalRosterCards.groups(config: config, roster: roster)
        func title(_ text: String) {
            let label = NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: 13, weight: .semibold)
            label.lineBreakMode = .byTruncatingTail
            rows.addArrangedSubview(label)
            label.widthAnchor.constraint(lessThanOrEqualTo: rows.widthAnchor).isActive = true
        }
        func entry(_ agent: CotalRosterCard, id: String?) {
            let caption = "\(agent.name) · \(agent.status)"
            let view: NSView
            if let id {
                let button = makeButton(caption, id, false)
                button.isEnabled = roster.availability == .current
                button.cell?.lineBreakMode = .byTruncatingTail
                view = button
            } else {
                view = NSTextField(wrappingLabelWithString: caption)
            }
            view.toolTip = [caption, agent.activity].compactMap { $0 }.joined(separator: "\n")
            rows.addArrangedSubview(view)
            view.widthAnchor.constraint(lessThanOrEqualTo: rows.widthAnchor).isActive = true
        }
        if let mac = config.tiles.firstIndex(where: { $0.kind == .macAnchor }) {
            title("Mac Workspace")
            let local = groups[mac].filter { !$0.unmapped }
            if local.isEmpty { rows.addArrangedSubview(NSTextField(labelWithString: "No Mac agents")) }
            for agent in local { entry(agent, id: config.tiles[mac].id) }
            let unassigned = groups[mac].filter(\.unmapped)
            if !unassigned.isEmpty { title("Unassigned") }
            for agent in unassigned { entry(agent, id: nil) }
        }
        for (index, tile) in config.tiles.enumerated() where tile.kind != .macAnchor {
            if !groups[index].isEmpty || removed.contains(tile.id) { title(tile.label) }
            for agent in groups[index] { entry(agent, id: tile.id) }
            if removed.contains(tile.id) {
                let button = makeButton("Add Back", tile.id, true)
                button.setAccessibilityLabel("Add back " + tile.label)
                rows.addArrangedSubview(button)
            }
        }
    }
}

private final class FlippedSidebarDocument: NSView {
    override var isFlipped: Bool { true }
}
#endif
