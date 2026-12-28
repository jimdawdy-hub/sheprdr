#if canImport(CSheprdrRDP)
import CSheprdrRDP
import Foundation

struct MicrophoneDevice: Equatable {
    let id: UInt32
    let uid: String
    let name: String
}

enum MicrophoneProblem: Error { case permission, device, capture, channel }
typealias MicrophoneSink = @Sendable (UnsafeBufferPointer<Int16>, UInt64) -> Void

@MainActor
protocol MicrophoneInput: AnyObject {
    var devices: [MicrophoneDevice] { get }
    var authorized: Bool { get }
    var running: Bool { get }
    func requestPermission(_ reply: @escaping @MainActor (Bool) -> Void)
    func start(_ device: MicrophoneDevice, rate: UInt32, sink: @escaping MicrophoneSink) throws
    func stop()
}

private final class WorkspaceMedia {
    let raw = sheprdr_media_create()
    deinit { sheprdr_media_destroy(raw) }
}

// The transport retains the route until all FreeRDP callbacks have finished.
final class MicrophoneRoute {
    private let media: WorkspaceMedia
    let raw: OpaquePointer
    let tile: String
    var submit: (@Sendable (UInt64, UnsafeBufferPointer<Int16>, UInt64) -> Void)?

    fileprivate init?(_ media: WorkspaceMedia, tile: String, generation: UInt64) {
        guard let raw = sheprdr_media_connect(media.raw, tile, generation) else { return nil }
        self.media = media
        self.tile = tile
        self.raw = raw
    }

    deinit { sheprdr_media_session_destroy(raw) }
}

@MainActor
final class MicrophoneSharing {
    enum State { case off, waiting, ready, capturing }

    private struct Share {
        let route: MicrophoneRoute
        let label: String
        let device: MicrophoneDevice
        let grant: UInt64
    }

    private let media = WorkspaceMedia()
    private var share: Share?
    private var capture: UInt64 = 0
    private(set) var state = State.off
    var input: any MicrophoneInput
    var owner: String? { share?.route.tile }
    var onProblem: (MicrophoneProblem) -> Void = { _ in }

    init(input: any MicrophoneInput) { self.input = input }

    func connect(_ tile: String, generation: UInt64) -> MicrophoneRoute? {
        MicrophoneRoute(media, tile: tile, generation: generation)
    }

    func share(_ route: MicrophoneRoute, label: String, device: MicrophoneDevice,
               confirm: (String?) -> Bool) {
        let previous = share
        guard confirm(previous?.label), share?.grant == previous?.grant else { return }
        stop()
        let grant = sheprdr_media_request(route.raw, SHEPRDR_MICROPHONE, UInt64(device.id))
        guard grant != 0 else { return onProblem(.channel) }
        share = Share(route: route, label: label, device: device, grant: grant)
        state = .waiting
        input.requestPermission { [weak self] allowed in
            guard let self, self.share?.grant == grant else { return }
            let accepted = sheprdr_media_permission(route.raw, SHEPRDR_MICROPHONE, grant, allowed)
            self.refresh()
            if accepted && !allowed { self.onProblem(.permission) }
        }
    }

    func stop() {
        guard let share else { return }
        _ = sheprdr_media_stop(share.route.raw, SHEPRDR_MICROPHONE, share.grant)
        self.share = nil
        capture = 0
        input.stop()
        state = .off
    }

    func refresh() {
        guard let share else { return }
        let status = sheprdr_media_status(share.route.raw, SHEPRDR_MICROPHONE)
        guard status.grant == share.grant else { return stop() }
        guard status.state != SHEPRDR_MEDIA_WAITING else { return }
        guard input.authorized else {
            stop()
            return onProblem(.permission)
        }
        guard input.devices.contains(share.device) else {
            stop()
            return onProblem(.device)
        }
        if status.capture != capture {
            input.stop()
            capture = status.capture
            if capture != 0 {
                let submit = share.route.submit
                do {
                    try input.start(share.device, rate: status.rate) { [capture] samples, time in
                        submit?(capture, samples, time)
                    }
                } catch {
                    stop()
                    return onProblem(.capture)
                }
            }
        }
        state = capture == 0 ? .ready : .capturing
    }
}
#endif
