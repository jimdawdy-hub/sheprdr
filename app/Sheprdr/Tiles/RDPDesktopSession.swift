#if canImport(CSheprdrRDP)
import CoreGraphics
import CSheprdrRDP
import Foundation

@MainActor
final class RDPDesktopSession: NativeDesktopSession {
    private struct Release: @unchecked Sendable {
        let handle: OpaquePointer
    }

    private final class Handle {
        let pointer: OpaquePointer

        init(_ pointer: OpaquePointer) { self.pointer = pointer }

        deinit {
            let release = Release(handle: pointer)
            DispatchQueue.global(qos: .userInitiated).async {
                sheprdr_rdp_destroy(release.handle)
            }
        }
    }

    let target: DesktopInputTarget
    private(set) var loginForTrustRetry: (username: String?, password: String?)?
    private var handle: Handle?
    private var lastRevision: UInt64 = 0
    private var pasteInProgress = false

    init?(tile: WorkspaceConfig.Tile, generation: UInt64, username: String?, password: String?) {
        guard tile.kind == .rdp, let host = tile.host, let port = tile.port,
              let width = tile.width, let height = tile.height,
              let wirePort = UInt16(exactly: port), let wireWidth = UInt16(exactly: width),
              let wireHeight = UInt16(exactly: height) else { return nil }
        let pointer = host.withCString { hostname in
            withOptionalCString(username) { username in
                withOptionalCString(password) { password in
                    withOptionalCString(tile.normalizedCertificateSHA256) { fingerprint in
                        var options = SheprdrRDPOptions(
                            host: hostname, port: wirePort, width: wireWidth, height: wireHeight,
                            generation: generation, username: username, password: password, certificate_sha256: fingerprint
                        )
                        return sheprdr_rdp_start(&options)
                    }
                }
            }
        }
        guard let pointer else { return nil }
        self.target = DesktopInputTarget(id: tile.id, generation: generation, transport: .rdp)
        self.handle = Handle(pointer)
        if tile.certificateSHA256 == nil { loginForTrustRetry = (username, password) }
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

    func present(in view: NativeGuestView) {
        if let image = takeFrame() { view.presentRDP(image, revision: lastRevision) }
    }

    func paste(_ text: GuestPasteText, terminal: Bool) async throws {
        try Task.checkCancellation()
        guard let handle, !pasteInProgress else { throw GuestPasteError.unavailable }
        pasteInProgress = true
        defer { pasteInProgress = false }
        // xrdp can show the desktop before its clipboard service finishes connecting.
        let readyDeadline = ContinuousClock.now + .seconds(5)
        while !sheprdr_rdp_clipboard_ready(handle.pointer) {
            guard self.handle === handle, status == .ready, ContinuousClock.now < readyDeadline else { throw GuestPasteError.unavailable }
            try await Task.sleep(for: .milliseconds(25))
        }
        try Task.checkCancellation()
        let offered = text.rdpData.withUnsafeBytes { buffer in
            sheprdr_rdp_offer_text(handle.pointer, buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count)
        }
        guard offered else { throw GuestPasteError.unavailable }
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
            // A second paste must not replace the text while the guest is fetching the first one.
            let deliveryDeadline = ContinuousClock.now + .seconds(4)
            while !sheprdr_rdp_paste_data_sent(handle.pointer) {
                guard sheprdr_rdp_paste_result(handle.pointer) == SHEPRDR_PASTE_ACCEPTED else { throw GuestPasteError.unavailable }
                guard ContinuousClock.now < deliveryDeadline else { throw GuestPasteError.notRequested }
                try await Task.sleep(for: .milliseconds(10))
            }
        } catch {
            // After key delivery, a focus change must let the original guest finish its request.
            if !sentKeys || !Task.isCancelled { sheprdr_rdp_cancel_paste(handle.pointer) }
            throw error
        }
    }

    private func takeFrame() -> CGImage? {
        guard let pointer = handle?.pointer,
              let frame = sheprdr_rdp_snapshot(pointer, lastRevision) else { return nil }
        guard sheprdr_frame_generation(frame) == target.generation,
              let pixels = sheprdr_frame_pixels(frame) else {
            sheprdr_frame_release(frame)
            return nil
        }
        lastRevision = sheprdr_frame_revision(frame)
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
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo, provider: data, decode: nil,
            shouldInterpolate: true, intent: .defaultIntent
        )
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

    func disconnect() {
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

private func withOptionalCString<Result>(
    _ value: String?, _ operation: (UnsafePointer<CChar>?) -> Result
) -> Result {
    guard let value else { return operation(nil) }
    return value.withCString { operation($0) }
}
#endif
