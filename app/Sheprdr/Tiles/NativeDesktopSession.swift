#if canImport(CSheprdrRDP)
import Foundation

enum GuestPasteError: String, LocalizedError {
    case noText = "The Mac clipboard has no plain text to paste."
    case tooLarge = "The copied text exceeds the workspace clipboard size limit."
    case unsupportedText = "The copied text contains a null character."
    case unavailable = "This desktop could not accept the paste."
    case timeout = "The desktop did not acknowledge the paste."
    case notDelivered = "The text did not reach this desktop’s clipboard. Try again."
    case notRequested = "The guest application did not request the text. For an RDP terminal, try Command–Shift–V."
    var errorDescription: String? { rawValue }
}

struct GuestPasteText {
    let text: String

    init(_ text: String?, limit: Int) throws {
        guard let text, !text.isEmpty else { throw GuestPasteError.noText }
        guard text.utf8.count <= limit else { throw GuestPasteError.tooLarge }
        guard !text.utf8.contains(0) else { throw GuestPasteError.unsupportedText }
        self.text = text
    }

    /// CF_UNICODETEXT uses CRLF lines and a terminating UTF-16LE zero.
    var rdpData: Data {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return (lines.replacingOccurrences(of: "\n", with: "\r\n") + "\0").data(using: .utf16LittleEndian)!
    }
}

enum NativeDesktopStatus: Equatable {
    case connecting
    case ready
    case needsCertificateTrust(String)
    case signInRequired
    case disconnected
    case failed(String)
}

@MainActor
protocol NativeDesktopSession: AnyObject {
    var target: DesktopInputTarget { get }
    var status: NativeDesktopStatus { get }
    var microphone: MediaRoute? { get }
    var camera: MediaRoute? { get }
    var frameRevision: UInt64 { get }
    var lastDamageTime: TimeInterval? { get }
    func requestResize(width: Int, height: Int)
    func setAudioEnabled(_ enabled: Bool)
    var loginForTrustRetry: (username: String?, password: String?, remember: Bool)? { get }
    var allowsAutomaticReconnect: Bool { get }
    func present(in view: NativeGuestView)
    func paste(_ text: GuestPasteText, terminal: Bool) async throws
    func key(_ code: UInt16, down: Bool, repeated: Bool)
    func pointer(_ event: GuestPointerEvent)
    func synchronizeKeys(capsLock: Bool)
    func disconnect()
}

extension NativeDesktopSession {
    /// Shift–Insert reaches most Linux apps and Omarchy's terminals. Other terminals can bind it to the
    /// highlighted text instead of the clipboard, so the terminal chord stays available.
    func pressPasteKeys(terminal: Bool) {
        let (modifiers, key): ([UInt16], UInt16) = terminal ? ([0x3b, 0x38], 0x09) : ([0x38], 0x72)
        for modifier in modifiers { self.key(modifier, down: true, repeated: false) }
        self.key(key, down: true, repeated: false)
        self.key(key, down: false, repeated: false)
        for modifier in modifiers.reversed() { self.key(modifier, down: false, repeated: false) }
    }
}

extension NativeDesktopSession {
    var microphone: MediaRoute? { nil }
    var camera: MediaRoute? { nil }
    var frameRevision: UInt64 { 0 }
    var lastDamageTime: TimeInterval? { nil }
    func requestResize(width: Int, height: Int) {}
    func setAudioEnabled(_ enabled: Bool) {}
    var loginForTrustRetry: (username: String?, password: String?, remember: Bool)? { nil }
    var allowsAutomaticReconnect: Bool { false }
}
#endif
