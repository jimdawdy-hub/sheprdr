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
    var defaultInputID: UInt32 { get }
    var authorized: Bool { get }
    var running: Bool { get }
    func requestPermission(_ reply: @escaping @MainActor (Bool) -> Void)
    // Deliver converted samples serially to the sink for this capture only.
    func start(_ device: MicrophoneDevice, rate: UInt32, sink: @escaping MicrophoneSink) throws
    func stop()
}

// Keep the unfinished guest packet out of the 100 ms transport queue. Otherwise
// a large Mac callback can push the beginning of that packet out of the queue.
private final class MicrophonePackets: @unchecked Sendable {
    private let frames: Int
    private let batchLimit: Int
    private var pending: [Int16] = []
    private var firstTime: UInt64 = 0

    init(rate: UInt32, frames: UInt32) {
        self.frames = Int(frames)
        batchLimit = Int(rate / 10 / frames) * Int(frames)
        pending.reserveCapacity(batchLimit + self.frames)
    }

    func append(_ samples: UnsafeBufferPointer<Int16>, at time: UInt64,
                send: (UnsafeBufferPointer<Int16>, UInt64) -> Void) {
        if time < firstTime || time - firstTime >= 100 { pending.removeAll(keepingCapacity: true) }
        if pending.isEmpty { firstTime = time }
        pending.append(contentsOf: samples)
        let end = pending.count - pending.count % frames
        guard end > 0 else { return }
        // Wake once, after every complete packet in this callback is queued.
        // Otherwise the consumer can hold the lock during the next submit.
        let start = max(0, end - batchLimit)
        pending.withUnsafeBufferPointer {
            send(UnsafeBufferPointer(rebasing: $0[start..<end]), start == 0 ? firstTime : time)
        }
        pending.removeFirst(end)
        firstTime = time
    }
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
    private let defaults: UserDefaults
    private var share: Share?
    private var testID: UUID?
    var testing: Bool { testID != nil }
    private var capture: UInt64 = 0
    private(set) var state = State.off {
        didSet { if oldValue != state { onChange() } }
    }
    var input: any MicrophoneInput
    var owner: String? { share?.route.tile }
    var destination: String? { share?.label }
    var onChange: () -> Void = {}
    var onProblem: (MicrophoneProblem) -> Void = { _ in }

    init(input: any MicrophoneInput, defaults: UserDefaults = .standard) {
        self.input = input
        self.defaults = defaults
    }

    var enabled: Bool {
        get { defaults.bool(forKey: "microphone.enabled") }
        set {
            if !newValue { stop() }
            defaults.set(newValue, forKey: "microphone.enabled")
        }
    }

    func routeForConnection(_ tile: String, generation: UInt64) -> MicrophoneRoute? {
        enabled ? connect(tile, generation: generation) : nil
    }

    var stopOnFocusLoss: Bool {
        get { defaults.bool(forKey: "microphone.stopOnFocusLoss") }
        set { defaults.set(newValue, forKey: "microphone.stopOnFocusLoss") }
    }

    var stopWhenHidden: Bool {
        get { defaults.bool(forKey: "microphone.stopWhenHidden") }
        set { defaults.set(newValue, forKey: "microphone.stopWhenHidden") }
    }

    func focusChanged(to tile: String?) {
        if let owner, owner != tile, stopOnFocusLoss { stop() }
    }

    func visibilityChanged(for tile: String, visible: Bool) {
        if !visible && owner == tile && stopWhenHidden { stop() }
    }

    var shortcuts: [MicrophoneCommand: String] {
        get {
            let saved = defaults.dictionary(forKey: "microphone.shortcuts") ?? [:]
            return Dictionary(uniqueKeysWithValues: MicrophoneCommand.allCases.compactMap { command in
                (saved[command.rawValue] as? String).map { (command, $0) }
            })
        }
        set {
            let assigned = newValue.filter { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }
            defaults.set(Dictionary(uniqueKeysWithValues: assigned.map { ($0.key.rawValue, $0.value) }),
                         forKey: "microphone.shortcuts")
        }
    }

    private func deviceKey(_ tile: String?) -> String {
        tile.map { "microphone.tile." + $0 } ?? "microphone.default"
    }

    func selectedUID(for tile: String?) -> String? {
        defaults.string(forKey: deviceKey(tile))
    }

    func select(_ device: MicrophoneDevice?, for tile: String?) {
        guard selectedUID(for: tile) != device?.uid else { return }
        if tile == nil { stopTest() }
        if let owner, tile == owner || (tile == nil && selectedUID(for: owner) == nil) { stop() }
        defaults.set(device?.uid, forKey: deviceKey(tile))
    }

    func device(for tile: String?) -> MicrophoneDevice? {
        let devices = input.devices
        if let uid = selectedUID(for: tile) ?? selectedUID(for: nil) {
            return devices.first { $0.uid == uid }
        }
        let id = input.defaultInputID
        return devices.first { $0.id == id }
    }

    func diagnostics(for route: MicrophoneRoute?) -> String {
        let permission = input.authorized ? "access allowed" : "access not granted"
        let source = share.flatMap { $0.route === route ? $0.device : nil } ?? device(for: route?.tile)
        let summary = "Microphone · \(source?.name ?? "input unavailable") · \(permission)"
        guard let route else { return summary + "\nAUDIN disabled on this connection" }
        let status = sheprdr_media_status(route.raw, SHEPRDR_MICROPHONE)
        if status.unavailable { return summary + "\nAUDIN unavailable" }
        if status.capture != 0 {
            return summary + "\nAUDIN · \(status.rate) Hz · \(status.frames) frames per packet"
        }
        return summary + (status.grant == 0 ? "\nSharing off" : "\nWaiting for access or a guest recording app")
    }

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
        // Display updates slow down when a window is covered or minimized.
        Task { [weak self] in
            while self?.share?.grant == grant {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                guard self?.share?.grant == grant else { return }
                self?.refresh()
            }
        }
        input.requestPermission { [weak self] allowed in
            guard let self, self.share?.grant == grant else { return }
            let accepted = sheprdr_media_permission(route.raw, SHEPRDR_MICROPHONE, grant, allowed)
            self.refresh()
            if accepted && !allowed { self.onProblem(.permission) }
        }
    }

    func stop() {
        stopTest()
        guard let share else { return }
        _ = sheprdr_media_stop(share.route.raw, SHEPRDR_MICROPHONE, share.grant)
        self.share = nil
        capture = 0
        input.stop()
        state = .off
    }

    func startTest(_ device: MicrophoneDevice, level: @escaping @MainActor (Double) -> Void) {
        guard !testing, share == nil else { return }
        let id = UUID()
        testID = id
        onChange()
        input.requestPermission { [weak self] allowed in
            guard let self, self.testID == id else { return }
            guard allowed && self.input.authorized else {
                self.stopTest()
                return self.onProblem(.permission)
            }
            guard self.input.devices.contains(device) else {
                self.stopTest()
                return self.onProblem(.device)
            }
            do {
                try self.input.start(device, rate: 48000) { [weak self] samples, _ in
                    let peak = samples.reduce(0) { max($0, abs(Int($1))) }
                    Task { @MainActor in
                        if self?.testID == id { level(Double(peak) / 32768) }
                    }
                }
            } catch {
                self.stopTest()
                return self.onProblem(.capture)
            }
            Task { [weak self] in
                while self?.testID == id {
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                    guard let self, self.testID == id else { return }
                    if !self.input.authorized || !self.input.running || !self.input.devices.contains(device) {
                        self.stopTest()
                        return self.onProblem(self.input.authorized ? .device : .permission)
                    }
                }
            }
        }
    }

    func stopTest() {
        guard testing else { return }
        testID = nil
        input.stop()
        onChange()
    }

    func refresh() {
        guard let share else { return }
        let status = sheprdr_media_status(share.route.raw, SHEPRDR_MICROPHONE)
        if status.unavailable {
            stop()
            return onProblem(.channel)
        }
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
                let packets = MicrophonePackets(rate: status.rate, frames: status.frames)
                do {
                    try input.start(share.device, rate: status.rate) { [capture] samples, time in
                        packets.append(samples, at: time) { submit?(capture, $0, $1) }
                    }
                } catch {
                    stop()
                    return onProblem(.capture)
                }
            }
        }
        if capture != 0 && !input.running {
            stop()
            return onProblem(.capture)
        }
        state = capture == 0 ? .ready : .capturing
    }
}
#endif
