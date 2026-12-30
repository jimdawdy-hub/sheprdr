#if canImport(CSheprdrRDP)
import CSheprdrRDP
import Foundation

struct CameraDevice: Equatable {
    let uid: String
    let name: String
}

enum CameraQuality: String, CaseIterable {
    case low, balanced, high

    var format: SheprdrCameraFormat {
        switch self {
        case .low: return .init(width: 640, height: 360, fps: 15)
        case .balanced: return .init(width: 1280, height: 720, fps: 30)
        case .high: return .init(width: 1920, height: 1080, fps: 30)
        }
    }

    var title: String { "\(rawValue.capitalized) · \(format.height)p · \(format.fps) fps" }
}

enum CameraProblem: Error { case permission, device, capture, channel, encoder, format }

// Some hardware encoders hold a picture until the next input arrives.
// Only the two pictures being encoded may be outstanding.
struct CameraCadence {
    private let fps: UInt64
    private var next: UInt64 = 0
    private var forceNext = true
    private(set) var pending = Set<UInt64>()
    private(set) var forceKeyframe = false
    private(set) var sequence: UInt64 = 0

    init(quality: CameraQuality) { fps = UInt64(quality.format.fps) }

    mutating func begin(at time: UInt64, ready: Bool) -> Bool {
        let now = time * fps
        guard ready, pending.count < 2, now + 2 * fps >= next else { return false }
        next = max(next + 1000, now + 1000 - 2 * fps)
        sequence += 1
        pending.insert(sequence)
        forceKeyframe = forceNext
        forceNext = false
        return true
    }

    mutating func finish(_ sequence: UInt64, delivered: Bool) {
        pending.remove(sequence)
        if !delivered { forceNext = true }
    }
}

// Encoder callbacks retain one route and its original capture ID. Only the
// thread-safe C interface is accessed from the video queue.
struct CameraFeed: @unchecked Sendable {
    let route: MediaRoute
    let capture: UInt64

    var wantsFrame: Bool { sheprdr_media_video_ready(route.raw, capture) }

    func submit(_ picture: CameraPicture, sequence: UInt64, recorded: UInt64) -> Bool {
        picture.bytes.withUnsafeBytes {
            sheprdr_media_submit_video(route.raw, capture, sequence, picture.keyframe, $0.baseAddress, $0.count, recorded)
        }
    }
}

@MainActor
protocol CameraInput: AnyObject {
    var devices: [CameraDevice] { get }
    var defaultUID: String? { get }
    var authorized: Bool { get }
    func isConnected(_ device: CameraDevice) -> Bool
    func requestPermission(_ reply: @escaping @MainActor (Bool) -> Void)
    // A nil feed is a local preview with no encoder or RDP route.
    func start(_ device: CameraDevice, quality: CameraQuality, feed: CameraFeed?,
               failure: @escaping @MainActor (CameraProblem) -> Void)
    func stop()
}

@MainActor
final class CameraSharing {
    enum State: String {
        case off = "Off"
        case waiting = "Waiting for permission"
        case waitingForDesktop = "Waiting for desktop support"
        case ready = "Ready"
        case capturing = "Capturing"
        case sending = "Sending"
    }

    private struct Share {
        let route: MediaRoute
        let label: String
        let device: CameraDevice
        let quality: CameraQuality
        let grant: UInt64
    }

    var input: any CameraInput
    private let defaults: UserDefaults
    private var share: Share?
    private var generation: UInt64 = 0
    private var capture: UInt64 = 0
    private var preview: CameraDevice?
    private var previewStarted = false
    var previewing: Bool { preview != nil }
    var owner: String? { share?.route.tile }
    var destination: String? { share?.label }
    var onChange: () -> Void = {}
    var onProblem: (CameraProblem) -> Void = { _ in }
    private(set) var state = State.off {
        didSet { if state != oldValue { onChange() } }
    }

    init(input: any CameraInput, defaults: UserDefaults = .standard) {
        self.input = input
        self.defaults = defaults
    }

    var enabled: Bool {
        get { defaults.bool(forKey: "camera.enabled") }
        set {
            if !newValue { stop() }
            defaults.set(newValue, forKey: "camera.enabled")
        }
    }

    var stopOnFocusLoss: Bool {
        get { defaults.bool(forKey: "camera.stopOnFocusLoss") }
        set { defaults.set(newValue, forKey: "camera.stopOnFocusLoss") }
    }

    var stopWhenHidden: Bool {
        get { defaults.bool(forKey: "camera.stopWhenHidden") }
        set { defaults.set(newValue, forKey: "camera.stopWhenHidden") }
    }

    func focusChanged(to tile: String?) {
        if let owner, owner != tile, stopOnFocusLoss { stop() }
    }

    func visibilityChanged(for tile: String, visible: Bool) {
        if !visible && owner == tile && stopWhenHidden { stop() }
    }

    private func key(_ name: String, _ tile: String?) -> String {
        "camera.\(name)." + (tile.map { "tile." + $0 } ?? "default")
    }

    func selectedUID(for tile: String?) -> String? { defaults.string(forKey: key("device", tile)) }

    func device(for tile: String?) -> CameraDevice? {
        let uid = selectedUID(for: tile) ?? selectedUID(for: nil) ?? input.defaultUID
        return input.devices.first { $0.uid == uid }
    }

    func selectedQuality(for tile: String?) -> CameraQuality? {
        defaults.string(forKey: key("quality", tile)).flatMap(CameraQuality.init(rawValue:))
    }

    func quality(for tile: String?) -> CameraQuality {
        selectedQuality(for: tile) ?? selectedQuality(for: nil) ?? .balanced
    }

    func select(_ device: CameraDevice?, for tile: String?) {
        guard selectedUID(for: tile) != device?.uid else { return }
        if tile == nil { stopPreview() }
        if let owner, tile == owner || (tile == nil && selectedUID(for: owner) == nil) { stop() }
        defaults.set(device?.uid, forKey: key("device", tile))
    }

    func setQuality(_ value: CameraQuality?, for tile: String?) {
        guard selectedQuality(for: tile) != value else { return }
        if tile == nil { stopPreview() }
        if let owner, tile == owner || (tile == nil && selectedQuality(for: owner) == nil) { stop() }
        defaults.set(value?.rawValue, forKey: key("quality", tile))
    }

    func share(_ route: MediaRoute, label: String, device: CameraDevice, confirm: (String?) -> Bool) {
        guard enabled, route.cameraEnabled, !sheprdr_media_status(route.raw, SHEPRDR_CAMERA).unavailable
        else { return onProblem(.channel) }
        let before = generation
        let quality = quality(for: route.tile)
        guard confirm(destination), before == generation, enabled, quality == self.quality(for: route.tile) else { return }
        guard let index = input.devices.firstIndex(of: device) else { return onProblem(.device) }
        stop()
        let grant = sheprdr_media_request_camera(route.raw, UInt64(index + 1), quality.format)
        guard grant != 0 else { return onProblem(.channel) }
        share = Share(route: route, label: label, device: device, quality: quality, grant: grant)
        state = .waiting
        monitor()
        input.requestPermission { [weak self] allowed in
            guard let self, self.share?.grant == grant else { return }
            let accepted = sheprdr_media_permission(route.raw, SHEPRDR_CAMERA, grant, allowed && self.input.authorized)
            self.refresh()
            if accepted && (!allowed || !self.input.authorized) { self.onProblem(.permission) }
        }
    }

    func stop() {
        generation &+= 1
        if let share { _ = sheprdr_media_stop(share.route.raw, SHEPRDR_CAMERA, share.grant) }
        let wasPreview = previewing
        share = nil
        capture = 0
        preview = nil
        previewStarted = false
        input.stop()
        state = .off
        if wasPreview { onChange() }
    }

    private func fail(_ problem: CameraProblem) {
        stop()
        onProblem(problem)
    }

    func startPreview(_ device: CameraDevice) {
        guard !previewing, share == nil else { return }
        generation &+= 1
        preview = device
        onChange()
        input.requestPermission { [weak self, generation] allowed in
            guard let self, self.generation == generation, self.previewing else { return }
            guard allowed && self.input.authorized else { return self.fail(.permission) }
            guard self.input.isConnected(device) else { return self.fail(.device) }
            self.previewStarted = true
            self.start(device, quality: self.quality(for: nil), feed: nil)
            self.onChange()
            self.monitor()
        }
    }

    func stopPreview() { if previewing { stop() } }

    private func monitor() {
        Task { [weak self, generation] in
            while self?.generation == generation {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                guard self?.generation == generation else { return }
                self?.refresh()
            }
        }
    }

    private func start(_ device: CameraDevice, quality: CameraQuality, feed: CameraFeed?) {
        input.start(device, quality: quality, feed: feed) { [weak self, generation, capture] problem in
            guard let self, self.generation == generation, self.capture == capture else { return }
            self.fail(problem)
        }
    }

    func refresh() {
        if let preview, previewStarted {
            if !input.authorized { return fail(.permission) }
            if !input.isConnected(preview) { return fail(.device) }
        }
        guard let share else { return }
        let status = sheprdr_media_status(share.route.raw, SHEPRDR_CAMERA)
        if status.unavailable { return fail(.channel) }
        guard status.grant == share.grant else { return stop() }
        guard status.state != SHEPRDR_MEDIA_WAITING else { return }
        guard input.authorized else { return fail(.permission) }
        guard input.isConnected(share.device) else { return fail(.device) }
        if capture != status.capture {
            input.stop()
            capture = status.capture
            if capture != 0 {
                start(share.device, quality: share.quality, feed: CameraFeed(route: share.route, capture: capture))
            }
        }
        guard self.share != nil else { return }
        if capture != 0 {
            state = status.video_sent > 0 ? .sending : .capturing
        } else {
            state = status.announced ? .ready : .waitingForDesktop
        }
    }

    func diagnostics(for route: MediaRoute?) -> String {
        let permission = input.authorized ? "access allowed" : "access not granted"
        let summary = "Camera · \(permission)"
        guard let route else { return summary + "\nCamera disabled on this connection" }
        let status = sheprdr_media_status(route.raw, SHEPRDR_CAMERA)
        if status.unavailable { return summary + "\nCamera channel unavailable. Reconnect." }
        guard let share, share.route === route, status.grant == share.grant else { return summary + "\nSharing off" }
        if state == .waiting { return summary + "\n\(state.rawValue)" }
        let device = summary + "\n\(share.device.name) · \(share.quality.title) · \(state.rawValue)"
        if state == .waitingForDesktop {
            return device + "\nCheck Windows camera redirection or check that the Sheprdr Camera receiver is running on Linux xrdp."
        }
        return device
            + "\nLatest capture · Frames queued \(status.video_queued) · Sent \(status.video_sent)"
            + "\nSince sharing · Starts \(status.video_starts) · Sent \(status.video_total_sent)"
            + "\nPicture requests \(status.video_requests) · Refused \(status.video_refused)"
    }
}
#endif
