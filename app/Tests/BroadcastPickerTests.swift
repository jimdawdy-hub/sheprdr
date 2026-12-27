#if canImport(CSheprdrRDP)
import AppKit
import Testing
@testable import SheprdrCompanion

extension NativeWorkspaceShellTests {
    private func pickerWindow() -> NSWindow {
        _ = NSApplication.shared
        return NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 650),
                        styleMask: [.titled], backing: .buffered, defer: false)
    }

    private func choice(_ id: String, label: String = "Workspace", host: String = "desk.test",
                        port: Int? = 3390) throws -> (WorkspaceConfig.Tile, DesktopInputTarget) {
        var fields: [String: Any] = ["id": id, "label": label, "host": host, "kind": port == nil ? "moonlight" : "rdp"]
        fields["port"] = port
        let data = try JSONSerialization.data(withJSONObject: fields)
        let tile = try JSONDecoder().decode(WorkspaceConfig.Tile.self, from: data)
        return (tile, DesktopInputTarget(id: id, generation: 1, transport: port == nil ? .moonlight : .rdp))
    }

    @Test func broadcastPickerDistinguishesDuplicateLabelsBeforeConfirming() throws {
        let window = pickerWindow()
        let desktops = try [choice("rdp-01"), choice("gpu-02", host: "2001:db8::2", port: nil)]
        _ = BroadcastPicker(window: window, desktops: desktops) { _ in Issue.record("Unexpected broadcast") }
        let sheet = try #require(window.attachedSheet)
        defer { window.endSheet(sheet) }
        let root = try #require(sheet.contentView)
        root.layoutSubtreeIfNeeded()
        let boxes = buttons("Workspace", in: sheet)
        try #require(boxes.count == 2)
        for (id, endpoint) in [("rdp-01", "desk.test:3390"), ("gpu-02", "[2001:db8::2]:47989")] {
            let detail = try #require(root.setupViews.compactMap { $0 as? NSTextField }.first {
                $0.stringValue.contains(id) && $0.stringValue.contains(endpoint)
            })
            #expect(!detail.visibleRect.isEmpty)
            let box = try #require(boxes.first { $0.accessibilityLabel()?.contains(id) == true })
            #expect(box.accessibilityLabel()?.contains(endpoint) == true)
            #expect(box.state == .off)
        }
        let cancel = try #require(buttons("Cancel", in: sheet).first)
        let start = try #require(buttons("Start Broadcast", in: sheet).first)
        boxes.first?.performClick(nil)
        #expect(!start.isEnabled)
        boxes.last?.performClick(nil)
        #expect(start.isEnabled && start.keyEquivalent != "\r")
        #expect(cancel.keyEquivalent == "\u{1b}")
        #expect(sheet.defaultButtonCell === cancel.cell)
    }

    @Test(arguments: [0, 1])
    func broadcastPickerExplainsHowToAddRecipients(_ count: Int) throws {
        let window = pickerWindow()
        let desktops = try (0..<count).map { try choice("rdp-\($0)") }
        _ = BroadcastPicker(window: window, desktops: desktops) { _ in Issue.record("Insufficient recipients") }
        let sheet = try #require(window.attachedSheet)
        defer { window.endSheet(sheet, returnCode: .alertSecondButtonReturn) }
        let root = try #require(sheet.contentView)
        #expect(root.setupLabels.contains { $0.contains("Connect") && $0.contains("at least two") })
        buttons("Workspace", in: sheet).first?.performClick(nil)
        let start = try #require(buttons("Start Broadcast", in: sheet).first)
        #expect(!start.isEnabled)
    }

    @Test func broadcastPickerKeepsLongListsAndNamesReachable() throws {
        let window = pickerWindow()
        let label = String(repeating: "Long workspace name ", count: 8)
        let host = String(repeating: "office.", count: 14) + "test"
        let desktops = try (0..<24).map { try choice("desk-\($0)", label: "\(label)\($0)", host: host) }
        _ = BroadcastPicker(window: window, desktops: desktops) { _ in Issue.record("Unexpected broadcast") }
        let sheet = try #require(window.attachedSheet)
        defer { window.endSheet(sheet) }
        let root = try #require(sheet.contentView)
        root.layoutSubtreeIfNeeded()
        #expect(sheet.frame.width < window.frame.width && sheet.frame.height < window.frame.height)
        let first = try #require(buttons(label + "0", in: sheet).first)
        let last = try #require(buttons(label + "23", in: sheet).first)
        let scroll = try #require(first.enclosingScrollView)
        let document = try #require(scroll.documentView)
        #expect(scroll.hasVerticalScroller && document.frame.height > scroll.contentSize.height)
        #expect(first.visibleRect.width >= first.alignmentRect(forFrame: first.bounds).width)
        #expect(first.cell?.lineBreakMode == .byTruncatingTail)
        #expect(first.toolTip?.contains(first.title) == true)
        let detail = try #require(document.setupViews.compactMap { $0 as? NSTextField }.first {
            $0.stringValue.contains("desk-0")
        })
        #expect(detail.visibleRect.width >= detail.bounds.width - 1)
        #expect(detail.toolTip?.contains(host) == true)
        last.scrollToVisible(last.bounds)
        #expect(last.visibleRect.width >= last.alignmentRect(forFrame: last.bounds).width)
        #expect(last.visibleRect.height >= last.bounds.height - 1)
    }
}
#endif
