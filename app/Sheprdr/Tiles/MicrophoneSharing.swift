#if canImport(CSheprdrRDP)
import CSheprdrRDP
import Foundation

struct MicrophoneDevice: Equatable {
    let id: UInt32
    let uid: String
    let name: String

    // Voice processing can publish temporary, private aggregate devices.
    // User-created public aggregates are still valid choices.
    static func listedInput(id: UInt32, uid: String?, name: String?,
                            hidden: Bool, privateAggregate: Bool) -> Self? {
        guard !hidden, !privateAggregate, let uid, let name else { return nil }
        return Self(id: id, uid: uid, name: name)
    }
}

enum MicrophoneProblem: Error { case permission, device, outputChanged, capture, channel }
typealias MicrophoneSink = @Sendable (UnsafeBufferPointer<Int16>, UInt64) -> Void

@MainActor
protocol MicrophoneInput: AnyObject {
    var devices: [MicrophoneDevice] { get }
    func isConnected(_ device: MicrophoneDevice) -> Bool
    var defaultInputID: UInt32 { get }
    var authorized: Bool { get }
    var running: Bool { get }
    var outputChanged: Bool { get }
    var statistics: MicrophoneCaptureStats? { get }
    func requestPermission(_ reply: @escaping @MainActor (Bool) -> Void)
    // Deliver converted samples serially to the sink for this capture only.
    func start(_ device: MicrophoneDevice, rate: UInt32, sink: @escaping MicrophoneSink) throws
    func stop()
}

private final class WorkspaceMedia {
    let raw = sheprdr_media_create()
    deinit { sheprdr_media_destroy(raw) }
}

// The transport retains the route until all FreeRDP callbacks have finished.
final class MediaRoute {
    private let media: WorkspaceMedia
    let raw: OpaquePointer
    let tile: String
    let microphoneEnabled: Bool
    let cameraEnabled: Bool
    var submit: (@Sendable (UInt64, UnsafeBufferPointer<Int16>, UInt64) -> Void)?

    fileprivate init?(_ media: WorkspaceMedia, tile: String, generation: UInt64,
                      microphone: Bool = true, camera: Bool = false) {
        guard let raw = sheprdr_media_connect(media.raw, tile, generation) else { return nil }
        self.media = media
        self.tile = tile
        self.raw = raw
        microphoneEnabled = microphone
        cameraEnabled = camera
    }

    deinit { sheprdr_media_session_destroy(raw) }
}

@MainActor
final class MicrophoneSharing {
    enum State { case off, waiting, ready, capturing }

    private struct Share {
        let route: MediaRoute
        let label: String
        let device: MicrophoneDevice
        let grant: UInt64
    }

    private let media = WorkspaceMedia()
    private let defaults: UserDefaults
    private var share: Share?
    private var stopGeneration: UInt64 = 0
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

    func routeForConnection(_ tile: String, generation: UInt64, cameraEnabled: Bool = false) -> MediaRoute? {
        guard enabled || cameraEnabled else { return nil }
        return MediaRoute(media, tile: tile, generation: generation, microphone: enabled, camera: cameraEnabled)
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

    func diagnostics(for route: MediaRoute?) -> String {
        let permission = input.authorized ? "access allowed" : "access not granted"
        let source = share.flatMap { $0.route === route ? $0.device : nil } ?? device(for: route?.tile)
        let summary = "Microphone · \(source?.name ?? "input unavailable") · \(permission)"
        guard let route else { return summary + "\nAUDIN disabled on this connection" }
        let status = sheprdr_media_status(route.raw, SHEPRDR_MICROPHONE)
        if status.unavailable { return summary + "\nAUDIN unavailable" }
        if status.capture != 0 {
            var detail = summary + "\nAUDIN · \(status.rate) Hz · \(status.frames) frames per packet"
            detail += "\nRDP queue · \(status.discarded_samples) samples discarded"
            if status.capture == capture, let stats = input.statistics {
                detail += "\nMac input · \(stats.frames) frames per callback (peak \(stats.largest)) · \(stats.dropped) callbacks dropped"
            }
            return detail
        }
        return summary + (status.grant == 0 ? "\nSharing off" : "\nWaiting for access or a guest recording app")
    }

    func connect(_ tile: String, generation: UInt64) -> MediaRoute? {
        MediaRoute(media, tile: tile, generation: generation)
    }

    func share(_ route: MediaRoute, label: String, device: MicrophoneDevice,
               confirm: (String?) -> Bool) {
        guard route.microphoneEnabled else { return onProblem(.channel) }
        // A lock or sleep can arrive during the first confirmation, before
        // there is a grant to revoke. A move can also replace the grant.
        let generation = stopGeneration
        guard confirm(share?.label), stopGeneration == generation else { return }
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
        stopGeneration &+= 1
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
            guard self.input.isConnected(device) else {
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
            // Voice processing may change the current input during startup.
            if let problem = self.captureProblem {
                self.stopTest()
                return self.onProblem(problem)
            }
            Task { [weak self] in
                while self?.testID == id {
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                    guard let self, self.testID == id else { return }
                    if let problem = self.inputProblem(device) ?? self.captureProblem {
                        self.stopTest()
                        return self.onProblem(problem)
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

    private func inputProblem(_ device: MicrophoneDevice) -> MicrophoneProblem? {
        if !input.authorized { return .permission }
        return input.isConnected(device) ? nil : .device
    }

    private var captureProblem: MicrophoneProblem? {
        if input.outputChanged { return .outputChanged }
        return input.running ? nil : .capture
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
        if let problem = inputProblem(share.device) {
            stop()
            return onProblem(problem)
        }
        if status.capture != capture {
            input.stop()
            capture = status.capture
            if capture != 0 {
                let submit = share.route.submit
                let limit = Int(status.rate / 10)
                do {
                    try input.start(share.device, rate: status.rate) { [capture] samples, time in
                        // Submit once per callback. The transport assembles guest packets
                        // without giving fresh samples the timestamp of a previous callback.
                        submit?(capture, UnsafeBufferPointer(rebasing: samples.suffix(limit)), time)
                    }
                } catch {
                    stop()
                    return onProblem(.capture)
                }
            }
        }
        if capture != 0, let problem = captureProblem {
            stop()
            return onProblem(problem)
        }
        state = capture == 0 ? .ready : .capturing
    }
}
#endif
