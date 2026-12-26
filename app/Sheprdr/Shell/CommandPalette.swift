import AppKit

struct PaletteCommand {
    let title: String
    let detail: String
    let action: @MainActor () -> Void

    static func matching(_ entries: [Self], query: String) -> [Self] {
        func normalize(_ text: String) -> String {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
        }

        let words = normalize(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return entries }
        let phrase = words.joined(separator: " ")
        let ranked = entries.compactMap { entry -> (command: Self, rank: Int)? in
            let title = normalize(entry.title)
            let detail = normalize(entry.detail)
            var rank = title == phrase ? -20 : 0
            for word in words {
                let nameRank = distance(word, in: title)
                let detailRank = distance(word, in: detail).map { $0 + 20 }
                guard let best = [nameRank, detailRank].compactMap({ $0 }).min() else { return nil }
                rank += best
            }
            return (entry, rank)
        }
        return ranked.sorted { $0.rank < $1.rank }.map(\.command)
    }

    private static func distance(_ word: String, in value: String) -> Int? {
        if value == word { return 0 }
        if value.hasPrefix(word) { return 5 }
        if let range = value.range(of: word) {
            return value[..<range.lowerBound].last?.isLetter == true ? 15 : 10
        }
        var start = value.startIndex
        var gaps = 0
        for letter in word {
            guard let match = value[start...].firstIndex(of: letter) else { return nil }
            gaps += value.distance(from: start, to: match)
            start = value.index(after: match)
        }
        return 40 + gaps
    }
}

@MainActor
final class CommandPalette: NSPanel, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let search = NSSearchField()
    private let table = NSTableView()
    private let empty = NSTextField(labelWithString: "No matching commands")
    private var commands: [PaletteCommand] = []
    private var matches: [PaletteCommand] = []
    private var onDismiss: ((Bool) -> Void)?
    private(set) var dismissedByFocusLoss = false

    override var canBecomeKey: Bool { true }

    init() {
        _ = NSApplication.shared
        let size = NSRect(x: 0, y: 0, width: 560, height: 352)
        super.init(contentRect: size, styleMask: .borderless, backing: .buffered, defer: false)
        title = "Command Palette"
        isReleasedWhenClosed = false
        isFloatingPanel = true
        level = .floating
        collectionBehavior.insert(.fullScreenAuxiliary)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true

        let panel = NSVisualEffectView(frame: size)
        panel.material = .popover
        panel.state = .active
        panel.wantsLayer = true
        panel.layer?.cornerRadius = 14
        panel.layer?.cornerCurve = .continuous
        panel.layer?.masksToBounds = true
        contentView = panel

        search.frame = NSRect(x: 16, y: 304, width: 528, height: 32)
        search.controlSize = .large
        search.placeholderString = "Find a desktop or command"
        search.setAccessibilityLabel("Search commands")
        search.maximumRecents = 0
        search.delegate = self
        panel.addSubview(search)
        initialFirstResponder = search

        let scroll = NSScrollView(frame: NSRect(x: 10, y: 34, width: 540, height: 260))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        table.frame = scroll.contentView.bounds
        table.headerView = nil
        table.style = .inset
        table.rowHeight = 30
        table.backgroundColor = .clear
        table.setAccessibilityLabel("Matching commands")
        let column = NSTableColumn(identifier: .init("command"))
        column.title = "Command"
        column.width = scroll.contentSize.width
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.addTableColumn(column)
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(clicked)
        table.allowsTypeSelect = false
        scroll.documentView = table
        panel.addSubview(scroll)
        table.sizeLastColumnToFit()

        empty.frame = NSRect(x: 15, y: 162, width: 530, height: 24)
        empty.alignment = .center
        empty.textColor = .secondaryLabelColor
        panel.addSubview(empty)
        let hints = NSTextField(labelWithString: "↑ ↓  Select      ↩  Run      esc  Close")
        hints.setAccessibilityLabel("Use arrow keys to select, Return to run and Escape to close.")
        hints.frame = NSRect(x: 16, y: 9, width: 528, height: 16)
        hints.alignment = .right
        hints.textColor = .secondaryLabelColor
        hints.font = .systemFont(ofSize: 11, weight: .medium)
        panel.addSubview(hints)
    }

    required init?(coder: NSCoder) { return nil }

    func show(commands: [PaletteCommand], relativeTo window: NSWindow, onDismiss: @escaping (Bool) -> Void) {
        if self.onDismiss != nil { close() }
        dismissedByFocusLoss = false
        self.commands = commands
        self.onDismiss = onDismiss
        search.stringValue = ""
        updateMatches()
        let parent = window.frame
        let screen = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? parent
        let x = min(screen.maxX - frame.width, parent.midX - frame.width / 2)
        let y = min(screen.maxY - frame.height, parent.midY - frame.height / 2 + 36)
        setFrameOrigin(NSPoint(x: max(screen.minX, x), y: max(screen.minY, y)))
        makeKeyAndOrderFront(nil)
        makeFirstResponder(search)
    }

    override func resignKey() {
        super.resignKey()
        if onDismiss != nil { dismissedByFocusLoss = true }
        close()
    }

    override func close() { finish(nil) }

    private func finish(_ command: PaletteCommand?) {
        guard let dismiss = onDismiss else { return }
        onDismiss = nil
        commands.removeAll()
        matches.removeAll()
        super.close()
        dismiss(command != nil)
        command?.action()
    }

    func controlTextDidChange(_ notification: Notification) {
        updateMatches()
    }

    private func updateMatches() {
        matches = PaletteCommand.matching(commands, query: search.stringValue)
        table.reloadData()
        empty.isHidden = !matches.isEmpty
        select(row: 0)
    }

    private func select(row: Int) {
        guard matches.indices.contains(row) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc private func clicked() {
        guard matches.indices.contains(table.clickedRow) else { return }
        finish(matches[table.clickedRow])
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           (firstResponder as? NSTextView)?.hasMarkedText() != true {
            switch event.keyCode {
            case 53: close()
            case 125: select(row: table.selectedRow + 1)
            case 126: select(row: table.selectedRow - 1)
            case 36, 76:
                if matches.indices.contains(table.selectedRow) { finish(matches[table.selectedRow]) }
            default: super.sendEvent(event)
            }
            return
        }
        super.sendEvent(event)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { matches.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard matches.indices.contains(row) else { return nil }
        let command = matches[row]
        let title = NSTextField(labelWithString: command.title)
        title.font = .systemFont(ofSize: 13, weight: .medium)
        title.lineBreakMode = .byTruncatingTail
        let detail = NSTextField(labelWithString: command.detail)
        detail.lineBreakMode = .byTruncatingMiddle
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detail.widthAnchor.constraint(greaterThanOrEqualToConstant: min(180, detail.intrinsicContentSize.width)).isActive = true
        let item = NSStackView(views: [title, NSView(), detail])
        item.translatesAutoresizingMaskIntoConstraints = true
        item.autoresizingMask = [.width]
        item.alignment = .centerY
        item.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 6)
        item.setAccessibilityElement(true)
        item.setAccessibilityRole(.cell)
        item.setAccessibilityLabel([command.title, command.detail].filter { !$0.isEmpty }.joined(separator: " "))
        return item
    }
}
