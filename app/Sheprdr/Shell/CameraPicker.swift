#if canImport(CSheprdrRDP)
import AppKit

extension CameraSharing {
    func devicePicker(for tile: String?) -> NSPopUpButton {
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 26), pullsDown: false)
        picker.setAccessibilityLabel("Camera")
        picker.autoenablesItems = false
        picker.addItem(withTitle: tile == nil ? "System default camera" : "Use Settings camera")
        let preferred = selectedUID(for: tile)
        for device in input.devices {
            let item = NSMenuItem(title: device.name, action: nil, keyEquivalent: "")
            item.representedObject = device
            picker.menu?.addItem(item)
            if device.uid == preferred { picker.select(item) }
        }
        if preferred != nil && picker.indexOfSelectedItem == 0 {
            picker.addItem(withTitle: "Selected camera unavailable")
            picker.selectItem(at: picker.numberOfItems - 1)
            picker.selectedItem?.isEnabled = false
        }
        return picker
    }

    func selectItem(_ picker: NSPopUpButton, for tile: String?) {
        guard let item = picker.selectedItem, item.isEnabled else { return }
        let device = item.representedObject as? CameraDevice
        if let device, !input.isConnected(device) { return onProblem(.device) }
        select(device, for: tile)
    }

    func qualityPicker(for tile: String?) -> NSPopUpButton {
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 26), pullsDown: false)
        picker.setAccessibilityLabel("Camera quality")
        if tile != nil { picker.addItem(withTitle: "Use Settings quality") }
        let selected = tile == nil ? quality(for: nil) : selectedQuality(for: tile)
        for value in CameraQuality.allCases {
            picker.addItem(withTitle: value.title)
            picker.lastItem?.representedObject = value
            if selected == value { picker.selectItem(at: picker.numberOfItems - 1) }
        }
        return picker
    }
}
#endif
