#if canImport(CSheprdrRDP)
import AppKit

extension MicrophoneSharing {
    func devicePicker(for tile: String?) -> NSPopUpButton {
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 26), pullsDown: false)
        picker.setAccessibilityLabel("Microphone")
        picker.autoenablesItems = false
        picker.addItem(withTitle: tile == nil ? "System default input" : "Use Settings default")
        let preferred = selectedUID(for: tile)
        for device in input.devices {
            let item = NSMenuItem(title: device.name, action: nil, keyEquivalent: "")
            item.representedObject = device
            picker.menu?.addItem(item)
            if device.uid == preferred { picker.select(item) }
        }
        if preferred != nil && picker.indexOfSelectedItem == 0 {
            picker.addItem(withTitle: "Selected microphone unavailable")
            picker.selectItem(at: picker.numberOfItems - 1)
            picker.selectedItem?.isEnabled = false
        }
        return picker
    }

    func selectItem(_ picker: NSPopUpButton, for tile: String?) {
        guard let item = picker.selectedItem, item.isEnabled else { return }
        let device = item.representedObject as? MicrophoneDevice
        if let device, !input.devices.contains(device) { return onProblem(.device) }
        select(device, for: tile)
    }
}
#endif
