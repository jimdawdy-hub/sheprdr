#if canImport(CSheprdrRDP)
import CoreGraphics
import CSheprdrRDP
import Foundation

extension DesktopAudio {
    var rdpReceiver: SheprdrRDPAudio {
        SheprdrRDPAudio(receive: { context, samples, count, rate, channels in
            guard let context else { return }
            let audio = Unmanaged<DesktopAudio>.fromOpaque(context).takeUnretainedValue()
            guard let samples else { return audio.setEnabled(false) }
            audio.append(UnsafeBufferPointer(start: samples, count: count),
                         sampleRate: Int(rate), channels: Int(channels), rdp: true)
        }, context: Unmanaged.passUnretained(self).toOpaque())
    }
}

@MainActor
final class RDPDesktopSession: RDPClipboardSession {
    private struct Release: @unchecked Sendable {
        let handle: OpaquePointer
        let audio: DesktopAudio
        let media: MediaRoute?
    }

    private final class Handle: @unchecked Sendable {
        let pointer: OpaquePointer
        let audio: DesktopAudio
        let media: MediaRoute?

        init(_ pointer: OpaquePointer, audio: DesktopAudio, media: MediaRoute?) {
            self.pointer = pointer
            self.audio = audio
            self.media = media
            media?.submit = { [weak self] capture, samples, recorded in
                guard let self else { return }
                _ = sheprdr_rdp_submit_microphone(self.pointer, capture, samples.baseAddress, samples.count, recorded)
            }
        }

        deinit {
            audio.setEnabled(false)
            let release = Release(handle: pointer, audio: audio, media: media)
            DispatchQueue.global(qos: .userInitiated).async {
                withExtendedLifetime(release) { sheprdr_rdp_destroy(release.handle) }
            }
        }
    }

    let target: DesktopInputTarget
    private(set) var loginForTrustRetry: (username: String?, password: String?, remember: Bool)?
    private var handle: Handle?
    var microphone: MediaRoute? { handle?.media?.microphoneEnabled == true ? handle?.media : nil }
    var camera: MediaRoute? { handle?.media?.cameraEnabled == true ? handle?.media : nil }
    private(set) var display: RDPDisplay
    private var pasteInProgress = false
    var explicitClipboardFingerprints = Set<Int>()
    var cancelPaste: (OpaquePointer) -> Void = sheprdr_rdp_cancel_paste
    private var pendingDelivery: ContinuousClock.Instant?

    init?(tile: WorkspaceConfig.Tile, generation: UInt64, username: String?, password: String?,
          remember: Bool = false, media: MediaRoute? = nil) {
        let dynamicResolution = tile.dynamicResolution == true
        guard tile.kind == .rdp, let host = tile.host, let port = tile.port,
              let width = tile.width, let height = tile.height,
              let wirePort = UInt16(exactly: port), let wireWidth = UInt16(exactly: width),
              let wireHeight = UInt16(exactly: height) else { return nil }
        let audio = DesktopAudio()
        let pointer = host.withCString { hostname in
            withOptionalCString(username) { username in
                withOptionalCString(password) { password in
                    withOptionalCString(tile.normalizedCertificateSHA256) { fingerprint in
                        var options = SheprdrRDPOptions(
                            host: hostname, port: wirePort, width: wireWidth, height: wireHeight,
                            generation: generation, username: username, password: password,
                            certificate_sha256: fingerprint, dynamic_resolution: dynamicResolution,
                            audio: audio.rdpReceiver,
                            microphone: media?.microphoneEnabled == true ? media?.raw : nil,
                            camera: media?.cameraEnabled == true ? media?.raw : nil
                        )
                        return sheprdr_rdp_start(&options)
                    }
                }
            }
        }
        guard let pointer else { return nil }
        self.target = DesktopInputTarget(id: tile.id, generation: generation, transport: .rdp)
        self.display = RDPDisplay(generation: generation, dynamicResolution: dynamicResolution)
        self.handle = Handle(pointer, audio: audio, media: media)
        if tile.certificateSHA256 == nil { loginForTrustRetry = (username, password, remember) }
    }

    var status: NativeDesktopStatus {
        guard let pointer = handle?.pointer else { return .disconnected }
        let status = sheprdr_rdp_status(pointer)
        switch status.phase {
        case SHEPRDR_RDP_CONNECTING: return .connecting
        case SHEPRDR_RDP_READY:
            loginForTrustRetry = nil
            return .ready
        case SHEPRDR_RDP_FAILED:
            let certificate = sheprdr_rdp_certificate_failure(pointer)
            if certificate.certificate_changed {
                return .failed("RDP certificate changed. Verify the change before resetting trust in VM Setup.")
            }
            if certificate.certificate_outside_validity {
                return .failed("RDP certificate expired or not yet valid.")
            }
            if let fingerprint = certificate.first_use_sha256 {
                return .needsCertificateTrust(String(cString: fingerprint))
            }
            return Self.connectionFailure(status.protocol_error)
        default: return .disconnected
        }
    }

    var allowsAutomaticReconnect: Bool {
        guard let pointer = handle?.pointer else { return false }
        let state = sheprdr_rdp_status(pointer)
        return state.phase == SHEPRDR_RDP_FAILED && Self.isTransient(state.protocol_error)
    }

    static func isTransient(_ code: UInt32) -> Bool {
        // Only DNS, unreachable host, transport loss, activation timeout and booting hosts are safe to retry.
        switch code {
        case 0x00020004, 0x00020005, 0x00020006, 0x0002000D, 0x0002001C, 0x0002001D: return true
        default: return false
        }
    }

    static func connectionFailure(_ code: UInt32) -> NativeDesktopStatus {
        switch code {
        case 0: return .disconnected
        case 0x00010001, 0x00010002, 0x0001000B, 0x0001000C, 0x00011196:
            return .failed("The RDP server closed the session.")
        case 0x00010005: return .failed("Another connection took over this RDP session.")
        case 0x0001000A, 0x00020009, 0x00020014, 0x00020015, 0x0002001B: return .signInRequired
        case 0x00020004, 0x00020005: return .failed("RDP host name not found. Check DNS and the profile address.")
        case 0x00020006: return .failed("RDP host unreachable or port refused. Check the address and port.")
        case 0x00020008: return .failed("RDP TLS handshake failed. Check the server certificate and clock.")
        case 0x0002000C: return .failed("RDP security negotiation failed. Check the server’s TLS and login settings.")
        case 0x0002000D: return .failed("The RDP network connection was lost.")
        case 0x0002001C: return .failed("The RDP connection timed out.")
        default:
            let detail = sheprdr_rdp_error(code)
            guard let message = detail.message, let category = detail.category,
                  !String(cString: category).contains("UNKNOWN"), String(cString: message) != "Unknown error." else {
                return .failed("RDP connection ended. Open Connection Doctor to check the host.")
            }
            return .failed(String(cString: message))
        }
    }

    var frameRevision: UInt64 {
        guard let handle else { return 0 }
        return sheprdr_rdp_frame_activity(handle.pointer).revision
    }

    var lastDamageTime: TimeInterval? {
        guard let handle else { return nil }
        let stamp = sheprdr_rdp_frame_activity(handle.pointer).damage_time_ns
        return stamp == 0 ? nil : TimeInterval(stamp) / 1_000_000_000
    }

    func requestResize(width: Int, height: Int) {
        guard let handle else { return }
        display.requestResize(width: width, height: height) { generation, width, height in
            _ = sheprdr_rdp_request_resize(handle.pointer, generation, width, height)
        }
    }

    private func image(presenting: Bool) -> CGImage? {
        guard let handle else { return nil }
        return display.image(presenting: presenting) { sheprdr_rdp_snapshot(handle.pointer, $0) }
    }

    func nativeScreenshot() -> CGImage? { image(presenting: false) }

    func present(in view: NativeGuestView) {
        if let image = image(presenting: true) { view.presentRDP(image, revision: display.revision) }
    }

    var clipboardReady: Bool {
        guard let handle else { return false }
        return sheprdr_rdp_clipboard_connected(handle.pointer)
    }

    var canOfferClipboard: Bool {
        guard let handle, !pasteInProgress, !waitingForDelivery(handle) else { return false }
        return sheprdr_rdp_clipboard_ready(handle.pointer)
    }

    func setClipboardActive(_ active: Bool) {
        if let handle { sheprdr_rdp_set_clipboard_active(handle.pointer, active) }
    }

    func revokeClipboardOffer() {
        if let handle { cancelPaste(handle.pointer) }
    }

    func takeClipboard() -> RDPClipboardPacket? {
        guard let handle else { return nil }
        return Self.clipboardPacket(sheprdr_rdp_take_clipboard(handle.pointer))
    }

    static func clipboardPacket(_ value: SheprdrRDPClipboardData) -> RDPClipboardPacket? {
        guard let bytes = value.data else { return nil }
        guard value.size > 0, value.size <= 64 * 1024 * 1024 + 124 else {
            free(bytes)
            return nil
        }
        let data = Data(bytesNoCopy: bytes, count: value.size, deallocator: .free)
        switch value.format {
        case SHEPRDR_RDP_CLIPBOARD_TEXT: return .unicode(data)
        case SHEPRDR_RDP_CLIPBOARD_DIB: return .dib(data)
        case SHEPRDR_RDP_CLIPBOARD_PNG: return .png(data)
        default: return nil
        }
    }

    func offerClipboard(_ value: RDPClipboardContent, manual: Bool) -> Bool {
        guard canOfferClipboard, let handle else { return false }
        return publish(value, on: handle, explicit: manual)
    }

    private func publish(_ value: RDPClipboardContent, on handle: Handle, explicit: Bool) -> Bool {
        switch value {
        case let .text(text):
            return text.rdpData.withUnsafeBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                return explicit ? sheprdr_rdp_offer_text(handle.pointer, bytes.baseAddress, bytes.count)
                    : sheprdr_rdp_sync_text(handle.pointer, bytes.baseAddress, bytes.count)
            }
        case let .image(image):
            return image.png.withUnsafeBytes { png in
                image.dib.withUnsafeBytes { dib in
                    sheprdr_rdp_offer_image(handle.pointer, png.bindMemory(to: UInt8.self).baseAddress, png.count,
                                            dib.bindMemory(to: UInt8.self).baseAddress, dib.count, explicit)
                }
            }
        }
    }

    func pasteImage(_ image: RDPClipboardImage, terminal: Bool) async throws {
        try await paste(.image(image), terminal: terminal)
    }

    func paste(_ text: GuestPasteText, terminal: Bool) async throws {
        try await paste(.text(text), terminal: terminal)
    }

    // Cancellation after the key chord must not replace the owner's data mid-fetch.
    private func waitingForDelivery(_ handle: Handle) -> Bool {
        guard let pendingDelivery else { return false }
        return ContinuousClock.now < pendingDelivery &&
            sheprdr_rdp_paste_result(handle.pointer) == SHEPRDR_PASTE_ACCEPTED &&
            !sheprdr_rdp_paste_data_sent(handle.pointer)
    }

    private func paste(_ value: RDPClipboardContent, terminal: Bool) async throws {
        try Task.checkCancellation()
        guard let handle, !pasteInProgress else { throw GuestPasteError.unavailable }
        pasteInProgress = true
        defer { pasteInProgress = false }
        // xrdp can show the desktop before its clipboard service finishes connecting.
        let readyDeadline = ContinuousClock.now + .seconds(5)
        var triedPromotion = false
        while true {
            try Task.checkCancellation()
            guard self.handle === handle, status == .ready, ContinuousClock.now < readyDeadline else { throw GuestPasteError.unavailable }
            if clipboardReady && !waitingForDelivery(handle) {
                // A matching automatic offer can be promoted before its ACK arrives.
                let ready = sheprdr_rdp_clipboard_ready(handle.pointer)
                if ready || !triedPromotion {
                    if publish(value, on: handle, explicit: true) { break }
                    guard !ready else { throw GuestPasteError.unavailable }
                    triedPromotion = true
                }
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        var sentKeys = false
        do {
            let deadline = ContinuousClock.now + .seconds(4)
            while sheprdr_rdp_paste_result(handle.pointer) == SHEPRDR_PASTE_WAITING {
                guard ContinuousClock.now < deadline else { throw GuestPasteError.timeout }
                try await Task.sleep(for: .milliseconds(10))
            }
            try Task.checkCancellation()
            guard self.handle === handle, sheprdr_rdp_paste_result(handle.pointer) == SHEPRDR_PASTE_ACCEPTED,
                  sheprdr_rdp_paste_keys(handle.pointer, terminal) else { throw GuestPasteError.unavailable }
            sentKeys = true
            // A second paste must wait for the first transfer, including images.
            let deliveryDeadline = ContinuousClock.now + .seconds(4)
            pendingDelivery = deliveryDeadline
            while !sheprdr_rdp_paste_data_sent(handle.pointer) {
                guard sheprdr_rdp_paste_result(handle.pointer) == SHEPRDR_PASTE_ACCEPTED else { throw GuestPasteError.unavailable }
                guard ContinuousClock.now < deliveryDeadline else { throw GuestPasteError.notRequested }
                try await Task.sleep(for: .milliseconds(10))
            }
            pendingDelivery = nil
        } catch {
            // After key delivery, a focus change must let the original guest finish its request.
            if !sentKeys || !Task.isCancelled { cancelPaste(handle.pointer) }
            throw error
        }
    }

    func key(_ code: UInt16, down: Bool, repeated: Bool) {
        guard let pointer = handle?.pointer, let key = NativeKeyboard.virtualKey(for: code) else { return }
        _ = sheprdr_rdp_virtual_key(pointer, key, NativeKeyboard.isExtended(code), down, repeated)
    }

    func pointer(_ event: GuestPointerEvent) {
        guard let pointer = handle?.pointer else { return }
        switch event {
        case let .move(pixel):
            sendPointer(pointer, flags: 0x0800, pixel: pixel)
        case let .button(button, down, pixel):
            let flag: UInt16
            switch button {
            case .left: flag = 0x1000
            case .right: flag = 0x2000
            case .middle: flag = 0x4000
            }
            sendPointer(pointer, flags: flag | (down ? 0x8000 : 0), pixel: pixel)
        case let .wheel(vertical, horizontal, pixel):
            if vertical != 0 {
                sendPointer(pointer, flags: 0x0200 | wheelFlag(vertical), pixel: pixel)
            }
            if horizontal != 0 {
                sendPointer(pointer, flags: 0x0400 | wheelFlag(horizontal), pixel: pixel)
            }
        }
    }

    func synchronizeKeys(capsLock: Bool) {
        guard let pointer = handle?.pointer else { return }
        _ = sheprdr_rdp_sync_keys(pointer, capsLock ? 4 : 0)
    }

    func setAudioEnabled(_ enabled: Bool) { handle?.audio.setEnabled(enabled) }

    func disconnect() {
        // A suspended paste can retain the handle until after disconnect returns.
        if let handle { sheprdr_rdp_begin_stop(handle.pointer) }
        setAudioEnabled(false)
        loginForTrustRetry = nil
        handle = nil
    }

    private func sendPointer(_ pointer: OpaquePointer, flags: UInt16, pixel: GuestPixel) {
        guard let x = UInt16(exactly: pixel.x), let y = UInt16(exactly: pixel.y) else { return }
        _ = sheprdr_rdp_pointer(pointer, flags, x, y)
    }

    private func wheelFlag(_ amount: Int) -> UInt16 {
        UInt16(truncatingIfNeeded: max(-255, min(255, amount))) & 0x01ff
    }
}

struct RDPDisplay {
    let generation: UInt64
    let dynamicResolution: Bool
    private(set) var revision: UInt64 = 0

    init(generation: UInt64, dynamicResolution: Bool = true) {
        self.generation = generation
        self.dynamicResolution = dynamicResolution
    }

    func requestResize(width: Int, height: Int, send: (UInt64, UInt32, UInt32) -> Void) {
        guard dynamicResolution, let width = UInt32(exactly: width), let height = UInt32(exactly: height) else { return }
        send(generation, width, height)
    }

    mutating func image(presenting: Bool, from snapshot: (UInt64) -> OpaquePointer?) -> CGImage? {
        guard let frame = snapshot(presenting ? revision : 0) else { return nil }
        guard sheprdr_frame_generation(frame) == generation,
              let pixels = sheprdr_frame_pixels(frame) else {
            sheprdr_frame_release(frame)
            return nil
        }
        let next = sheprdr_frame_revision(frame)
        let width = sheprdr_frame_width(frame)
        let height = sheprdr_frame_height(frame)
        let stride = sheprdr_frame_stride(frame)
        guard let data = CGDataProvider(
            dataInfo: UnsafeMutableRawPointer(frame), data: UnsafeRawPointer(pixels), size: stride * height,
            releaseData: { info, _, _ in
                if let info { sheprdr_frame_release(OpaquePointer(info)) }
            }
        ) else {
            sheprdr_frame_release(frame)
            return nil
        }
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue).union(.byteOrder32Little)
        let image = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo, provider: data, decode: nil,
            shouldInterpolate: true, intent: .defaultIntent
        )
        if presenting, image != nil { revision = next }
        return image
    }
}

private func withOptionalCString<Result>(
    _ value: String?, _ operation: (UnsafePointer<CChar>?) -> Result
) -> Result {
    guard let value else { return operation(nil) }
    return value.withCString { operation($0) }
}
#endif
