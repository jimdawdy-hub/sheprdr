import AppKit

@MainActor
final class ConnectionDoctor: NSViewController, NSPopoverDelegate {
    private static var active: NSPopover?
    private var probe: Task<Void, Never>?
    private weak var popover: NSPopover?
    private let tile: WorkspaceConfig.Tile
    private let reason: String
    private let actions: [(title: String, perform: () -> Void)]
    private let report = NSTextField(wrappingLabelWithString: "Checking network and desktop services…")

    @discardableResult
    static func show(for tile: WorkspaceConfig.Tile, reason: String, relativeTo anchor: NSView,
                     retry: @escaping () -> Void, edit: @escaping () -> Void,
                     forgetCertificate: @escaping () -> Void) -> NSPopover {
        active?.close()
        let doctor = ConnectionDoctor(for: tile, reason: reason, retry: retry, edit: edit,
                                      forgetCertificate: forgetCertificate)
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = doctor
        popover.contentSize = doctor.view.fittingSize
        popover.delegate = doctor
        doctor.popover = popover
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        guard popover.isShown else { return popover }
        active = popover
        doctor.probe = Task { [weak doctor] in
            let result: String
            do { result = try await ConnectionProbe.report(for: tile) }
            catch { result = error.localizedDescription }
            guard !Task.isCancelled, let doctor else { return }
            doctor.report.stringValue = result
            doctor.popover?.contentSize = doctor.view.fittingSize
        }
        return popover
    }

    func popoverDidClose(_ notification: Notification) {
        probe?.cancel()
        if Self.active === popover { Self.active = nil }
    }

    init(for tile: WorkspaceConfig.Tile, reason: String, retry: @escaping () -> Void,
         edit: @escaping () -> Void, forgetCertificate: @escaping () -> Void) {
        self.tile = tile
        self.reason = reason
        var actions = [("Retry", retry), ("Edit Profile", edit)]
        if tile.kind == .rdp, tile.certificateSHA256 != nil {
            actions.append(("Forget Certificate", forgetCertificate))
        }
        self.actions = actions
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { return nil }

    override func loadView() {
        let title = NSTextField(labelWithString: "Connection Doctor")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        let host = NSTextField(wrappingLabelWithString: tile.host ?? tile.label)
        host.textColor = .secondaryLabelColor
        let problem = NSTextField(wrappingLabelWithString: reason)
        let buttons = NSStackView()
        for (index, action) in actions.enumerated() {
            let button = NSButton(title: action.title, target: self, action: #selector(performAction(_:)))
            button.tag = index
            buttons.addArrangedSubview(button)
        }
        let panel = NSStackView(views: [title, host, problem, report, buttons])
        panel.orientation = .vertical
        panel.alignment = .leading
        panel.spacing = 10
        panel.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        for field in [host, problem, report] {
            field.isSelectable = true
            field.preferredMaxLayoutWidth = 360
            field.widthAnchor.constraint(equalToConstant: 360).isActive = true
        }
        view = panel
    }

    @objc private func performAction(_ sender: NSButton) {
        popover?.close()
        actions[sender.tag].perform()
    }
}
