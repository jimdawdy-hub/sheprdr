#if canImport(CSheprdrRDP)
import CSheprdrRDP
import Foundation
import Testing
@testable import SheprdrCompanion

@MainActor
final class TestCamera: CameraInput {
    let builtIn = CameraDevice(uid: "internal", name: "Front")
    let usb = CameraDevice(uid: "external", name: "USB")
    var devices: [CameraDevice] { unplugged ? [usb] : [builtIn, usb] }
    var defaultUID: String? { usb.uid }
    var unplugged = false
    var authorized = true
    var requests: [@MainActor (Bool) -> Void] = []
    var starts: [(CameraDevice, CameraQuality, CameraFeed?)] = []
    var failures: [@MainActor (CameraProblem) -> Void] = []
    var running = false

    func requestPermission(_ reply: @escaping @MainActor (Bool) -> Void) { requests.append(reply) }
    func isConnected(_ device: CameraDevice) -> Bool { devices.contains(device) }
    func start(_ device: CameraDevice, quality: CameraQuality, feed: CameraFeed?,
               failure: @escaping @MainActor (CameraProblem) -> Void) {
        #expect(!running)
        starts.append((device, quality, feed))
        failures.append(failure)
        running = true
    }
    func stop() { running = false }
}

@MainActor
struct CameraSharingTests {
    let input = TestCamera()
    let defaults = UserDefaults(suiteName: UUID().uuidString)!
    let mic: MicrophoneSharing
    let camera: CameraSharing
    let office: MediaRoute
    let other: MediaRoute

    init() throws {
        let mic = MicrophoneSharing(input: TestMicrophone(), defaults: defaults)
        self.mic = mic
        camera = CameraSharing(input: input, defaults: defaults)
        camera.enabled = true
        office = try #require(mic.routeForConnection("office", generation: 1, cameraEnabled: camera.enabled))
        other = try #require(mic.routeForConnection("other", generation: 1, cameraEnabled: true))
    }

    private func ask() {
        camera.share(office, label: "Office", device: input.builtIn) { _ in true }
    }

    private func open(_ route: MediaRoute) throws -> CameraFeed {
        let grant = sheprdr_media_status(route.raw, SHEPRDR_CAMERA).grant
        sheprdr_media_camera_announced(route.raw, grant, true)
        try #require(sheprdr_media_guest_open_camera(route.raw, grant) != 0)
        camera.refresh()
        return try #require(input.starts.last?.2)
    }

    @Test func independentlyOptedInChannelsUseOneSessionAndNeverAutoStart() throws {
        #expect(!CameraSharing(input: input, defaults: UserDefaults(suiteName: UUID().uuidString)!).enabled)
        #expect(office.cameraEnabled && !office.microphoneEnabled)
        mic.enabled = true
        let both = try #require(mic.routeForConnection("both", generation: 1, cameraEnabled: true))
        #expect(both.cameraEnabled && both.microphoneEnabled)
        let audio = try #require(mic.routeForConnection("mic", generation: 1))
        #expect(audio.microphoneEnabled && !audio.cameraEnabled)
        camera.share(audio, label: "Audio", device: input.usb) { _ in true }
        #expect(input.requests.isEmpty && input.starts.isEmpty && camera.owner == nil)
        let grant = sheprdr_media_request(both.raw, SHEPRDR_MICROPHONE, 5)
        #expect(sheprdr_media_permission(both.raw, SHEPRDR_MICROPHONE, grant, true))
        camera.share(both, label: "Both", device: input.usb) { _ in true }
        input.requests[0](true)
        _ = try open(both)
        sheprdr_media_camera_failed(both.raw)
        camera.refresh()
        #expect(!input.running && camera.owner == nil)
        #expect(sheprdr_media_status(both.raw, SHEPRDR_MICROPHONE).grant == grant)
    }

    @Test func noHardwareUntilPermissionAndGuestOpenAndNoStaleFrames() throws {
        ask()
        #expect(camera.state == .waiting && input.starts.isEmpty)
        let grant = sheprdr_media_status(office.raw, SHEPRDR_CAMERA).grant
        #expect(sheprdr_media_guest_open_camera(office.raw, grant) == 0)
        input.requests[0](true)
        #expect(camera.state == .waitingForDesktop && !input.running)
        sheprdr_media_camera_announced(office.raw, grant, true)
        camera.refresh()
        #expect(camera.state == .ready && !input.running)
        let stream = sheprdr_media_guest_open_camera(office.raw, grant)
        camera.refresh()
        #expect(camera.state == .capturing && input.running)
        let feed = try #require(input.starts.first?.2)
        let picture = try #require(CameraPicture(avcc: Data([2, 0x65, 1]), lengthSize: 1,
            parameterSets: [Data([0x67, 1]), Data([0x68, 2])]))
        #expect(feed.wantsFrame)
        #expect(feed.submit(picture, sequence: 1, recorded: 10))
        #expect(!feed.wantsFrame)
        var bytes = [UInt8](repeating: 0, count: 100)
        let capture = sheprdr_media_status(office.raw, SHEPRDR_CAMERA).capture
        #expect(sheprdr_media_take(other.raw, SHEPRDR_CAMERA, capture, &bytes, 100, 11) == 0)
        #expect(sheprdr_media_take(office.raw, SHEPRDR_CAMERA, capture, &bytes, 100, 11) == picture.bytes.count)
        #expect(feed.wantsFrame)
        #expect(sheprdr_media_guest_close(office.raw, SHEPRDR_CAMERA, stream))
        camera.refresh()
        #expect(!input.running && camera.state == .ready)
        let fresh = try open(office)
        input.failures[0](.capture)
        #expect(input.running && !feed.wantsFrame)
        #expect(!feed.submit(picture, sequence: 2, recorded: 12))
        #expect(fresh.submit(picture, sequence: 1, recorded: 13))
        camera.enabled = false
        #expect(!fresh.wantsFrame && !input.running && camera.state == .off)
        #expect(!fresh.submit(picture, sequence: 2, recorded: 14))
    }

    @Test func confirmationAndPermissionCannotSurviveStopOrReconnect() throws {
        camera.share(office, label: "Office", device: input.builtIn) { _ in camera.stop(); return true }
        #expect(input.requests.isEmpty)
        ask()
        camera.stop()
        ask()
        input.requests[0](true)
        #expect(camera.state == .waiting)
        input.requests[1](false)
        #expect(camera.state == .off && !input.running)
        ask()
        let replacement = try #require(mic.routeForConnection("office", generation: 2, cameraEnabled: true))
        input.requests[2](true)
        #expect(camera.owner == nil && !input.running)
        #expect(sheprdr_media_status(replacement.raw, SHEPRDR_CAMERA).grant == 0)
    }

    @Test func cameraDiagnosticsDistinguishOpeningFromSendingPictures() throws {
        ask()
        #expect(!camera.diagnostics(for: office).contains("Frames queued"))
        input.requests[0](true)
        #expect(camera.diagnostics(for: office).contains("xrdp"))
        let grant = sheprdr_media_status(office.raw, SHEPRDR_CAMERA).grant
        sheprdr_media_camera_announced(office.raw, grant, true)
        let stream = sheprdr_media_guest_open_camera(office.raw, grant)
        camera.refresh()
        let feed = try #require(input.starts.last?.2)
        #expect(camera.diagnostics(for: office).contains("Picture requests 0 · Refused 0"))
        sheprdr_media_camera_requested(office.raw, grant, true)
        #expect(camera.diagnostics(for: office).contains("Picture requests 1 · Refused 1"))
        let key = try #require(CameraPicture(avcc: Data([2, 0x65, 1]), lengthSize: 1,
            parameterSets: [Data([0x67, 1]), Data([0x68, 2])]))
        #expect(feed.submit(key, sequence: 1, recorded: 12))
        var bytes = [UInt8](repeating: 0, count: 100)
        sheprdr_media_camera_requested(office.raw, grant, false)
        #expect(sheprdr_media_take(office.raw, SHEPRDR_CAMERA, feed.capture, &bytes, 100, 13) > 0)
        camera.refresh()
        #expect(camera.diagnostics(for: office).contains("Frames queued 1 · Sent 0"))
        #expect(camera.state == .capturing)
        sheprdr_media_camera_sent(office.raw, feed.capture)
        camera.refresh()
        #expect(camera.state.rawValue == "Sending")
        #expect(camera.diagnostics(for: office).contains("Frames queued 1 · Sent 1"))
        #expect(sheprdr_media_guest_close(office.raw, SHEPRDR_CAMERA, stream))
        camera.refresh()
        #expect(camera.diagnostics(for: office).contains("Since sharing · Starts 1 · Sent 1"))
        _ = try open(office)
        #expect(camera.state == .capturing)
        let retry = camera.diagnostics(for: office)
        #expect(retry.contains("Latest capture · Frames queued 0 · Sent 0"))
        #expect(retry.contains("Since sharing · Starts 2 · Sent 1"))
        #expect(retry.contains("Picture requests 2 · Refused 1"))
        let elsewhere = camera.diagnostics(for: other)
        #expect(!elsewhere.contains("Frames queued") && !elsewhere.contains("Picture requests"))
        camera.stop()
        let off = camera.diagnostics(for: office)
        #expect(!off.contains("Frames queued") && !off.contains("Since sharing") && !off.contains("Picture requests"))
    }

    @Test func moveCancellationUnplugAndRevocationNeverSelectAnotherDevice() throws {
        ask()
        input.requests[0](true)
        let old = try open(office)
        camera.share(other, label: "Other", device: input.usb) { previous in
            #expect(previous == "Office")
            return false
        }
        #expect(old.wantsFrame && input.running && input.requests.count == 1)
        camera.share(other, label: "Other", device: input.builtIn) { $0 == "Office" }
        #expect(!input.running && !old.wantsFrame && camera.owner == other.tile)
        input.requests[1](true)
        _ = try open(other)
        input.unplugged = true
        camera.refresh()
        #expect(!input.running && camera.owner == nil && input.starts.count == 2)
        input.unplugged = false
        ask()
        input.requests[2](true)
        _ = try open(office)
        input.authorized = false
        camera.refresh()
        #expect(!input.running && camera.owner == nil)
    }

    @Test func revokedPreviewPermissionStopsCaptureAndCannotRestartIt() {
        var problems: [CameraProblem] = []
        camera.onProblem = { problems.append($0) }
        camera.startPreview(input.usb)
        input.requests[0](true)
        #expect(input.running)
        input.authorized = false
        camera.refresh()
        #expect(!camera.previewing && !input.running && problems == [.permission])
        input.authorized = true
        camera.refresh()
        #expect(!input.running && input.starts.count == 1)
    }

    @Test func previewStaysLocalAndNeverTakesAnActiveShare() throws {
        camera.startPreview(input.usb)
        camera.stopPreview()
        input.requests[0](true)
        #expect(!input.running)
        camera.startPreview(input.usb)
        input.requests[1](true)
        #expect(input.running && input.starts[0].2 == nil && camera.owner == nil)
        #expect(sheprdr_media_status(office.raw, SHEPRDR_CAMERA).grant == 0)
        camera.stopPreview()
        ask()
        input.requests[2](true)
        _ = try open(office)
        camera.startPreview(input.usb)
        #expect(input.requests.count == 3 && !camera.previewing && input.running)
        input.failures[1](.capture)
        #expect(camera.owner == nil && !input.running)
    }

    @Test func preferencesAreLocalAndChangingActiveQualityStopsTheCamera() throws {
        #expect(camera.device(for: nil) == input.usb && camera.quality(for: nil) == .balanced)
        camera.select(input.builtIn, for: nil)
        camera.setQuality(.low, for: "office")
        #expect(camera.device(for: "office") == input.builtIn)
        ask()
        input.requests[0](true)
        _ = try open(office)
        let video = sheprdr_media_status(office.raw, SHEPRDR_CAMERA).video
        #expect(video.width == 640 && video.height == 360 && video.fps == 15)
        camera.setQuality(.high, for: nil)
        #expect(input.running)
        camera.setQuality(nil, for: "office")
        #expect(!input.running && camera.quality(for: "office") == .high)
        let reopened = CameraSharing(input: input, defaults: defaults)
        #expect(reopened.owner == nil && reopened.device(for: nil) == input.builtIn)
        input.unplugged = true
        #expect(reopened.device(for: "office") == nil)
    }

    @Test func focusAndVisibilityOnlyStopTheSelectedDesktopWhenEnabled() throws {
        ask()
        input.requests[0](true)
        _ = try open(office)
        camera.focusChanged(to: other.tile)
        camera.visibilityChanged(for: office.tile, visible: false)
        #expect(input.running)
        camera.stopWhenHidden = true
        camera.visibilityChanged(for: other.tile, visible: false)
        #expect(input.running)
        camera.visibilityChanged(for: office.tile, visible: false)
        #expect(!input.running && camera.owner == nil)
        camera.stopOnFocusLoss = true
        ask()
        camera.focusChanged(to: nil)
        input.requests[1](true)
        #expect(camera.state == .off && !input.running)
    }

    @Test func guestEventsAndDisconnectWorkWithoutDisplayUpdates() async throws {
        ask()
        input.requests[0](true)
        let grant = sheprdr_media_status(office.raw, SHEPRDR_CAMERA).grant
        try #require(sheprdr_media_guest_open_camera(office.raw, grant) != 0)
        for _ in 0..<50 where !input.running { try await Task.sleep(for: .milliseconds(20)) }
        try #require(input.running)
        sheprdr_media_disconnect(office.raw)
        for _ in 0..<50 where input.running { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!input.running && camera.owner == nil)
        #expect(input.starts.count == 1)
    }

    @Test func encoderCanHoldOnePictureUntilTheNextInputWithoutForcingBoth() {
        var cadence = CameraCadence(quality: .low)
        let first = cadence.begin(at: 0, ready: true)
        #expect(first)
        #expect(cadence.forceKeyframe && cadence.sequence == 1)
        let early = cadence.begin(at: 33, ready: true)
        #expect(!early)
        let second = cadence.begin(at: 67, ready: true)
        #expect(second)
        #expect(!cadence.forceKeyframe && cadence.sequence == 2)
        let busy = cadence.begin(at: 133, ready: true)
        #expect(!busy)
        #expect(cadence.pending == [1, 2])
        cadence.finish(1, delivered: true)
        #expect(cadence.pending == [2])
        let pending = cadence.begin(at: 133, ready: false)
        #expect(!pending)
        cadence.finish(2, delivered: false)
        let recovery = cadence.begin(at: 200, ready: true)
        #expect(recovery)
        #expect(cadence.forceKeyframe && cadence.sequence == 3)
    }

    @Test(arguments: [20, 60, 100, 150])
    func bufferedEncoderKeepsSendingWhenGuestRequestsOnePictureAtATime(roundTrip: Int) throws {
        ask()
        input.requests[0](true)
        let feed = try open(office)
        let key = try #require(CameraPicture(avcc: Data([2, 0x65, 1]), lengthSize: 1,
            parameterSets: [Data([0x67, 1]), Data([0x68, 2])]))
        let delta = try #require(CameraPicture(avcc: Data([2, 0x41, 2]), lengthSize: 1, parameterSets: []))
        var cadence = CameraCadence(quality: .balanced)
        var held: (picture: CameraPicture, sequence: UInt64, recorded: UInt64)?
        var delivered = 0, keyframes = 0, request = 0
        var bytes = [UInt8](repeating: 0, count: 100)
        for time in 0..<6000 {
            if time >= request, sheprdr_media_take(office.raw, SHEPRDR_CAMERA, feed.capture, &bytes, 100, UInt64(time)) > 0 {
                delivered += 1
                request = time + roundTrip
            }
            guard time * 30 % 1000 < 30, cadence.begin(at: UInt64(time), ready: feed.wantsFrame) else { continue }
            let previous = held
            if cadence.forceKeyframe { keyframes += 1 }
            held = (cadence.forceKeyframe ? key : delta, cadence.sequence, UInt64(time))
            // The Intel encoder delivers the previous picture only after seeing this input.
            if let previous {
                let sent = feed.submit(previous.picture, sequence: previous.sequence, recorded: previous.recorded)
                cadence.finish(previous.sequence, delivered: sent)
            }
        }
        #expect(delivered >= min(180, 6000 / roundTrip) * 8 / 10)
        #expect(keyframes <= 3)
    }

    @Test(arguments: [20, 40, 60, 100])
    func onePictureAtATimeDoesNotProduceKeyframeStorms(roundTrip: Int) throws {
        ask()
        input.requests[0](true)
        let feed = try open(office)
        let key = try #require(CameraPicture(avcc: Data([2, 0x65, 1]), lengthSize: 1,
            parameterSets: [Data([0x67, 1]), Data([0x68, 2])]))
        let delta = try #require(CameraPicture(avcc: Data([2, 0x41, 2]), lengthSize: 1, parameterSets: []))
        var cadence = CameraCadence(quality: .balanced)
        var delivered = 0
        var keyframes = 0
        var bytes = [UInt8](repeating: 0, count: 100)
        for time in 0..<3000 {
            if time % roundTrip == 0, sheprdr_media_take(office.raw, SHEPRDR_CAMERA, feed.capture, &bytes, 100, UInt64(time)) > 0 {
                delivered += 1
            }
            if time * 30 % 1000 >= 30 || !cadence.begin(at: UInt64(time), ready: feed.wantsFrame) { continue }
            if cadence.forceKeyframe { keyframes += 1 }
            let sent = feed.submit(cadence.forceKeyframe ? key : delta, sequence: cadence.sequence, recorded: UInt64(time))
            cadence.finish(cadence.sequence, delivered: sent)
        }
        #expect(keyframes == 1)
        #expect(delivered >= min(90, 3000 / roundTrip) - 1)
    }
}
#endif
