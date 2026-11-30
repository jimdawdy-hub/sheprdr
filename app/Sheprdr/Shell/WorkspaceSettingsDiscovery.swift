import AppKit

/// The Scan button is the sole entry point to automatic endpoint discovery.
@MainActor
final class WorkspaceSettingsDiscovery: NSObject {
    let view = NSStackView()
    private let networks = DesktopDiscovery.localNetworks()
    private let network = NSPopUpButton()
    private let scan = NSButton()
    private let results = NSPopUpButton()
    private let use = NSButton()
    private let resultRow = NSStackView()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let onSelect: (DiscoveryCandidate, DiscoveryService) -> Void
    private var matches: [(DiscoveryCandidate, DiscoveryService)] = []
    private var task: Task<Void, Never>?

    init(onSelect: @escaping (DiscoveryCandidate, DiscoveryService) -> Void) {
        self.onSelect = onSelect
        super.init()
        network.addItems(withTitles: networks.map(\.label))
        if DesktopDiscovery.hasTailnetClient { network.addItem(withTitle: "Tailscale peers") }
        if network.numberOfItems == 0 { network.addItem(withTitle: "No network available") }
        network.setAccessibilityLabel("Network to scan")
        network.target = self
        network.action = #selector(changeScope)
        scan.title = "Scan"
        scan.target = self
        scan.action = #selector(toggleScan)
        scan.isEnabled = !networks.isEmpty || DesktopDiscovery.hasTailnetClient
        network.isEnabled = scan.isEnabled

        let line = NSStackView(views: [network, scan])
        view.orientation = .vertical
        view.alignment = .leading
        view.spacing = 4
        view.addArrangedSubview(line)
        results.setAccessibilityLabel("Discovered address and service")
        results.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        use.title = "Use Candidate"
        use.target = self
        use.action = #selector(useCandidate)
        resultRow.addArrangedSubview(results)
        resultRow.addArrangedSubview(use)
        view.addArrangedSubview(resultRow)
        view.addArrangedSubview(status)
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        resultRow.isHidden = true
        status.isHidden = true
        for row in [line, resultRow] {
            row.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        }
        status.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
    }

    @objc private func changeScope() {
        cancel()
        matches.removeAll()
        resultRow.isHidden = true
        status.isHidden = true
    }

    @objc private func toggleScan() {
        if task != nil {
            cancel()
            status.stringValue = "Scan canceled."
            return
        }
        matches.removeAll()
        resultRow.isHidden = true
        status.isHidden = false
        status.stringValue = "Scanning the selected network…"
        scan.title = "Cancel Scan"
        let selected = network.indexOfSelectedItem
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let found: [DiscoveryCandidate]
                if networks.indices.contains(selected) {
                    found = try await DesktopDiscovery.scan(.local(networks[selected]))
                } else {
                    found = try await DesktopDiscovery.scan(.tailnet)
                }
                try Task.checkCancellation()
                showResults(found)
            } catch {
                guard !Task.isCancelled else { return }
                status.stringValue = error.localizedDescription
            }
            task = nil
            scan.title = "Scan"
        }
    }

    private func showResults(_ candidates: [DiscoveryCandidate]) {
        matches = candidates.flatMap { candidate in candidate.services.map { (candidate, $0) } }
        results.removeAllItems()
        for (candidate, service) in matches {
            let name = candidate.name.flatMap { $0 == candidate.address ? nil : $0 }
            let device = name.map { "\($0) (\(candidate.address))" } ?? candidate.address
            results.addItem(withTitle: "\(device) · \(service.label)")
        }
        resultRow.isHidden = matches.isEmpty
        status.stringValue = matches.isEmpty ? "No supported desktops found. You can enter an address below."
            : "\(matches.count) desktop \(matches.count == 1 ? "service" : "services") found. Choose one to fill in a new profile."
    }

    @objc private func useCandidate() {
        let index = results.indexOfSelectedItem
        guard matches.indices.contains(index) else { return }
        onSelect(matches[index].0, matches[index].1)
    }

    func cancel() {
        task?.cancel()
        task = nil
        scan.title = "Scan"
    }
}
