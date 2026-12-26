#if canImport(CSheprdrRDP)
import AppKit

@MainActor
final class MeshInspector: NSObject, NSPopoverDelegate {
    let popover = NSPopover()
    private let health = NSTextField(labelWithString: "")
    private let spaceName = NSTextField(labelWithString: "")
    private let snapshot = NSTextField(labelWithString: "")
    private let reason = NSTextField(wrappingLabelWithString: "")
    private var restart: (() -> Void)?

    override init() {
        super.init()
        let title = NSTextField(labelWithString: "Mesh Inspector")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        health.font = .systemFont(ofSize: 12, weight: .medium)
        let header = NSStackView(views: [title, NSView(), health])
        let restart = NSButton(title: "Restart Watch", target: self, action: #selector(restartWatch))
        restart.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
        restart.imagePosition = .imageLeading
        let rows = NSStackView(views: [header, spaceName, snapshot, reason, NSStackView(views: [NSView(), restart])])
        rows.orientation = .vertical
        rows.alignment = .centerX
        rows.spacing = 8
        rows.edgeInsets = NSEdgeInsets(top: 16, left: 0, bottom: 14, right: 0)
        rows.widthAnchor.constraint(equalToConstant: 336).isActive = true
        for row in rows.arrangedSubviews {
            row.widthAnchor.constraint(equalToConstant: 304).isActive = true
        }
        spaceName.lineBreakMode = .byTruncatingTail
        snapshot.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        snapshot.textColor = .secondaryLabelColor
        reason.preferredMaxLayoutWidth = 304
        reason.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        let controller = NSViewController()
        controller.view = rows
        popover.contentViewController = controller
        popover.contentSize = rows.fittingSize
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
    }

    func show(roster: CotalRoster, space: String, relativeTo button: NSButton, restart: @escaping () -> Void) {
        guard button.window != nil else { return }
        self.restart = restart
        update(roster: roster, space: space)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxX)
    }

    func update(roster: CotalRoster, space: String) {
        guard restart != nil else { return }
        health.stringValue = roster.health.rawValue
        switch roster.health {
        case .healthy: health.textColor = .systemGreen
        case .degraded: health.textColor = .systemYellow
        case .disconnected: health.textColor = .systemRed
        case .connecting: health.textColor = .secondaryLabelColor
        }
        spaceName.stringValue = "Space · \(space)"
        spaceName.toolTip = space
        let time = roster.lastSnapshotAt?.ISO8601Format(.init(includingFractionalSeconds: true))
        snapshot.stringValue = "Last snapshot · " + (time ?? "None yet")
        reason.stringValue = roster.explanation
    }

    func close() {
        restart = nil
        popover.close()
    }

    func popoverDidClose(_ notification: Notification) { restart = nil }

    @objc private func restartWatch() {
        let action = restart
        close()
        action?()
    }
}

private extension CotalRoster {
    var explanation: String {
        switch issue {
        case .malformedRecord: return "A watch record could not be parsed. The roster is stale."
        case .unsupportedSchema(let version): return "Watch schema \(version) is unsupported. The roster is stale."
        case .oversizedRecord(let limit): return "A record exceeded \(limit) bytes. The roster is stale."
        case .observerGap: return "The observer connection changed. The roster is stale until the next snapshot."
        case .observerError: return "The observer reported an error. Check the space and your Cotal connection."
        case .observerEnded: return "The observer ended the stream. Waiting for a fresh snapshot."
        case .connectionLost: return "Cotal lost its connection to this space. The roster is stale."
        case .connectionError: return "Cotal reported a connection error. The roster is stale."
        case .launchFailed: return "Could not start Cotal. Check the executable in Settings → Integrations."
        case .readFailed: return "Could not read the watch stream. Restart the watcher to try again."
        case .watchExited(let code): return "The watcher exited with status \(code). Check the space and Cotal settings."
        case .watchSignalled(let signal): return "Signal \(signal) stopped the watcher. Restart it to try again."
        case nil:
            if warningReported { return "Cotal reported a connection warning." }
            return availability == .current ? "The roster is up to date." : "Waiting for a fresh roster snapshot."
        }
    }
}
#endif
