#if canImport(CSheprdrRDP)
import Foundation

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
    func present(in view: NativeGuestView)
    func key(_ code: UInt16, down: Bool, repeated: Bool)
    func pointer(_ event: GuestPointerEvent)
    func synchronizeKeys(capsLock: Bool)
    func disconnect()
}
#endif
