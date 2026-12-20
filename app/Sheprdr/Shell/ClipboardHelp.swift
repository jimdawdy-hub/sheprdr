import AppKit

@MainActor
enum ClipboardHelp {
    static func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 530, height: 510),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Clipboard Help"
        window.isReleasedWhenClosed = false
        window.minSize = CGSize(width: 370, height: 300)
        window.collectionBehavior.insert(.fullScreenAuxiliary)
        let page = SettingsForm()
        page.spacing = 10
        let sections = [
            ("Copy between guests", "Choose Shared in Settings → Clipboard. Copy text in the first guest, click the destination guest, and paste with that app’s shortcut. Both guests need connected clipboard helpers. The same copy is available on the Mac with ⌘–V. Shared is the default for new workspaces."),
            ("Copy from the Mac", "Copy with ⌘–C, focus the guest, and press ⌘–V or choose Edit → Paste. For an RDP terminal, ⌘–Shift–V sends Ctrl–Shift–V. Sunshine enters the text directly. These actions work in Shared and Mac → Guest even without a guest helper."),
            ("Use the guest’s own clipboard", "Most Linux and Windows apps use Ctrl–C and Ctrl–V. Many Linux terminals use Ctrl–Shift–C and Ctrl–Shift–V because Ctrl–C interrupts a command. Follow the shortcuts in the app’s Edit menu, including ⌘–Shift–C or ⌘–Shift–V where the app assigns them."),
            ("Choose a sharing direction", "Mac → Guest sends new Mac copies to every connected clipboard helper. Guest copies stay in their original guest. None stops all transfers through Sheprdr. You can still copy and paste within a guest using its own shortcuts."),
            ("Connect a guest clipboard", "With the Linux helper installed, run cliphub-linux owner x11 or cliphub-linux owner wayland inside the graphical login. In Settings → VM Setup, enter the guest’s SSH alias or user@host under Clipboard SSH. Set Display system to match and fill in Clipboard login if more than one login matches. Once the tile shows Clipboard connected, copy fresh text. The default limit is 1 MiB of plain text per copy."),
        ]
        for (title, body) in sections {
            let heading = NSTextField(labelWithString: title)
            heading.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
            page.addArrangedSubview(heading)
            let paragraph = NSTextField(wrappingLabelWithString: body)
            paragraph.isSelectable = true
            page.full(paragraph)
        }
        let scroll = page.scrollView()
        scroll.contentInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 12)
        window.contentView = scroll
        window.center()
        return window
    }
}
