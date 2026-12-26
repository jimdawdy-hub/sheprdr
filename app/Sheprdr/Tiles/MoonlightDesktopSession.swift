#if canImport(CSheprdrMoonlight)
import CSheprdrMoonlight
import CoreMedia
import Foundation
import VideoToolbox

extension SheprdrMoonlightStatus {
    var frameRevision: UInt64 { frame_revision }
    var lastDamageTime: TimeInterval? {
        last_damage_ns == 0 ? nil : TimeInterval(last_damage_ns) / 1_000_000_000
    }
}

@MainActor final class MoonlightRetirement {
    private var outstanding: [String: DispatchGroup] = [:]

    final class Lifetime {
        private let destroy: @Sendable () -> Void

        fileprivate init(_ destroy: @escaping @Sendable () -> Void) { self.destroy = destroy }

        deinit {
            DispatchQueue.global(qos: .userInitiated).async(execute: destroy)
        }
    }

    func hold(for id: String, _ destroy: @escaping @Sendable () -> Void) -> Lifetime {
        // An in-flight screenshot can outlive disconnect() and still retain the handle.
        let group = outstanding[id] ?? DispatchGroup()
        outstanding[id] = group
        group.enter()
        return Lifetime {
            destroy()
            group.leave()
            DispatchQueue.main.async {
                if self.outstanding[id] === group, group.wait(timeout: .now()) == .success {
                    self.outstanding[id] = nil
                }
            }
        }
    }

    func wait(for id: String) async throws {
        try Task.checkCancellation()
        guard let group = outstanding[id] else { return }
        // A cancelled iterator exits promptly without interrupting the native join.
        let (stream, signal) = AsyncStream.makeStream(of: Void.self)
        group.notify(queue: .main) { signal.finish() }
        var iterator = stream.makeAsyncIterator()
        _ = await iterator.next()
        try Task.checkCancellation()
    }
}

// Runs on the native socket reader. DesktopAudio copies the samples before
// returning, and the handle retains the callback owner until the reader joins.
private func playMoonlightSamples(_ context: UnsafeMutableRawPointer?, _ samples: UnsafePointer<Int16>?, _ count: Int) {
    guard let context, let samples, count > 0 else { return }
    let player = Unmanaged<DesktopAudio>.fromOpaque(context).takeUnretainedValue()
    player.append(UnsafeBufferPointer(start: samples, count: count), sampleRate: 48_000, channels: 2)
}

@MainActor final class MoonlightAudio {
    private let player: DesktopAudio
    private let register: (SheprdrMoonlightAudio?, UnsafeMutableRawPointer?) -> Void
    private var playing = false
    var enabled = false { didSet { update() } }
    var paused = false { didSet { update() } }

    init(player: DesktopAudio = DesktopAudio(),
         register: @escaping (SheprdrMoonlightAudio?, UnsafeMutableRawPointer?) -> Void) {
        self.player = player
        self.register = register
    }

    private func update() {
        let active = enabled && !paused
        guard active != playing else { return }
        playing = active
        player.setEnabled(active)
        if active {
            register(playMoonlightSamples, Unmanaged.passUnretained(player).toOpaque())
        } else {
            register(nil, nil)
        }
    }
}

@MainActor
final class MoonlightDesktopSession: NativeDesktopSession {
    static let retirement = MoonlightRetirement()

    static func waitForRetirement(of id: String) async throws {
        try await retirement.wait(for: id)
    }

    private struct Release: @unchecked Sendable {
        let pointer: OpaquePointer
        let audio: MoonlightAudio
    }

    private final class Handle {
        let pointer: OpaquePointer
        let audio: MoonlightAudio
        private let lifetime: MoonlightRetirement.Lifetime

        @MainActor init(_ pointer: OpaquePointer, id: String) {
            self.pointer = pointer
            audio = MoonlightAudio { callback, context in
                sheprdr_moonlight_set_audio(pointer, callback, context)
            }
            let release = Release(pointer: pointer, audio: audio)
            lifetime = MoonlightDesktopSession.retirement.hold(for: id) {
                withExtendedLifetime(release.audio) { sheprdr_moonlight_destroy(release.pointer) }
            }
        }
    }

    let target: DesktopInputTarget
    private var handle: Handle?
    private var modifiers: Set<UInt16> = []
    private var video = MoonlightPresentation()

    init?(tile: WorkspaceConfig.Tile, prepared: SunshinePreparedStream, generation: UInt64) {
        guard let host = tile.host, let width = tile.width, let height = tile.height, let fps = tile.fps,
              let wireWidth = UInt16(exactly: width), let wireHeight = UInt16(exactly: height),
              let wireFPS = UInt16(exactly: fps), prepared.key.count == 16, prepared.iv.count == 16 else {
            return nil
        }
        let pointer = host.withCString { hostname in
            prepared.server.appVersion.withCString { version in
                prepared.url.withCString { rtsp in
                    func start(_ gfe: UnsafePointer<CChar>?) -> OpaquePointer? {
                        prepared.key.withUnsafeBytes { key in
                            prepared.iv.withUnsafeBytes { iv in
                                var options = SheprdrMoonlightOptions(
                                    host: hostname, app_version: version, gfe_version: gfe, rtsp_url: rtsp,
                                    server_codec_modes: prepared.server.codecModes,
                                    width: wireWidth, height: wireHeight, fps: wireFPS, bitrate: 20_000,
                                    generation: generation, key: key.bindMemory(to: UInt8.self).baseAddress,
                                    iv: iv.bindMemory(to: UInt8.self).baseAddress
                                )
                                return sheprdr_moonlight_start(&options)
                            }
                        }
                    }
                    guard let gfe = prepared.server.gfeVersion else { return start(nil) }
                    return gfe.withCString(start)
                }
            }
        }
        guard let pointer else { return nil }
        target = DesktopInputTarget(id: tile.id, generation: generation, transport: .moonlight)
        handle = Handle(pointer, id: tile.id)
    }

    private var streamStatus: SheprdrMoonlightStatus? {
        handle.map { sheprdr_moonlight_status($0.pointer) }
    }

    var frameRevision: UInt64 { streamStatus?.frameRevision ?? 0 }
    var lastDamageTime: TimeInterval? { streamStatus?.lastDamageTime }

    var status: NativeDesktopStatus {
        guard let status = streamStatus else { return .disconnected }
        switch status.phase {
        case SHEPRDR_MOONLIGHT_CONNECTING: return .connecting
        case SHEPRDR_MOONLIGHT_READY: return .ready
        case SHEPRDR_MOONLIGHT_FAILED: return Self.connectionFailure(status.error_code)
        default: return .disconnected
        }
    }

    var allowsAutomaticReconnect: Bool {
        streamStatus.map(Self.isTransient) ?? false
    }

    static func isTransient(_ status: SheprdrMoonlightStatus) -> Bool {
        guard status.phase == SHEPRDR_MOONLIGHT_FAILED else { return false }
        switch status.error_code {
        case -100, -101, ETIMEDOUT, ECONNREFUSED, EHOSTUNREACH, ENETUNREACH, ECONNRESET, EPIPE: return true
        default: return false
        }
    }

    static func connectionFailure(_ code: Int32) -> NativeDesktopStatus {
        switch code {
        case 0: return .disconnected
        case -100: return .failed("No video received. Check that UDP port 47998 can reach this Mac.")
        case -101: return .failed("Incomplete video frames. Check network stability or lower the bitrate.")
        case -102: return .failed("Sunshine ended the stream early. Check screen capture on the host.")
        case -103: return .failed("The host stopped streaming protected content.")
        case -104: return .failed("The host could not convert video. Check the resolution and HDR settings.")
        case ETIMEDOUT: return .failed("The Sunshine connection timed out.")
        case ECONNREFUSED: return .failed("Connection refused. Check that Sunshine is running.")
        case EHOSTUNREACH, ENETUNREACH: return .failed("The Sunshine host is unreachable.")
        default: return .failed("Moonlight connection ended. Open Connection Doctor to check the host.")
        }
    }

    func setAudioEnabled(_ enabled: Bool) {
        handle?.audio.enabled = enabled
    }

    func setVideoPaused(_ paused: Bool) {
        guard let handle else { return }
        handle.audio.paused = paused
        sheprdr_moonlight_set_video_paused(handle.pointer, paused)
    }

    func captureNextFrame() async -> CGImage? {
        guard let handle, status == .ready else { return nil }
        let source = video
        let image = await source.captureNextFrame { sheprdr_moonlight_request_keyframe(handle.pointer) }
        return self.handle === handle && video === source && status == .ready ? image : nil
    }

    func present(in view: NativeGuestView) {
        guard let pointer = handle?.pointer else { return }
        let status = sheprdr_moonlight_status(pointer)
        guard status.phase == SHEPRDR_MOONLIGHT_READY, status.width > 0, status.height > 0 else { return }
        if view.streamNeedsReset {
            view.resetStream()
            video.cancelCapture()
            video = MoonlightPresentation()
            sheprdr_moonlight_request_keyframe(pointer)
            return
        }
        for _ in 0..<4 {
            guard view.streamCanAcceptFrames, let frame = sheprdr_moonlight_take_frame(pointer) else { break }
            defer { sheprdr_moonlight_frame_free(frame) }
            guard sheprdr_moonlight_frame_generation(frame) == target.generation,
                  let bytes = sheprdr_moonlight_frame_data(frame) else { continue }
            let annexB = Data(bytes: bytes, count: sheprdr_moonlight_frame_size(frame))
            guard let unit = try? H264AccessUnit(annexB: annexB), let sample = video.sample(unit) else {
                sheprdr_moonlight_request_keyframe(pointer)
                break
            }
            view.presentStream(
                sample, width: Int(status.width), height: Int(status.height),
                sequence: sheprdr_moonlight_frame_sequence(frame)
            )
        }
    }

    func key(_ code: UInt16, down: Bool, repeated: Bool) {
        guard let pointer = handle?.pointer, let key = NativeKeyboard.virtualKey(for: code) else { return }
        if NativeModifier(code: code) != nil {
            if down { modifiers.insert(code) } else { modifiers.remove(code) }
        }
        var flags: UInt8 = NativeKeyboard.isExtended(code) ? 0x10 : 0
        for family in modifiers.compactMap(NativeModifier.init(code:)) {
            switch family {
            case .shift: flags |= 0x01
            case .control: flags |= 0x02
            case .option: flags |= 0x04
            case .command: flags |= 0x08
            }
        }
        _ = sheprdr_moonlight_key(pointer, UInt16(key) | 0x8000, down, flags)
    }

    func pointer(_ event: GuestPointerEvent) {
        guard let pointer = handle?.pointer else { return }
        switch event {
        case let .move(pixel):
            _ = move(pointer, to: pixel)
        case let .button(button, down, pixel):
            guard move(pointer, to: pixel) else { return }
            let buttons: [GuestButton: UInt8] = [.left: 1, .middle: 2, .right: 3]
            if let button = buttons[button] { _ = sheprdr_moonlight_button(pointer, button, down) }
        case let .wheel(vertical, horizontal, pixel):
            guard move(pointer, to: pixel) else { return }
            _ = sheprdr_moonlight_scroll(pointer, Int16(clamping: vertical), Int16(clamping: horizontal))
        }
    }

    func synchronizeKeys(capsLock: Bool) {}

    func paste(_ text: GuestPasteText, terminal: Bool) async throws {
        try Task.checkCancellation()
        guard let handle, text.text.withCString({ sheprdr_moonlight_text(handle.pointer, $0, text.text.utf8.count) }) else {
            throw GuestPasteError.unavailable
        }
    }

    func disconnect() {
        // A screenshot can retain the handle after disconnect returns.
        if let handle { sheprdr_moonlight_begin_stop(handle.pointer) }
        setAudioEnabled(false)
        video.cancelCapture()
        handle = nil
        modifiers.removeAll()
    }

    private func move(_ pointer: OpaquePointer, to pixel: GuestPixel) -> Bool {
        guard let x = UInt16(exactly: pixel.x), let y = UInt16(exactly: pixel.y) else { return false }
        return sheprdr_moonlight_pointer(pointer, x, y)
    }
}

@MainActor final class MoonlightPresentation {
    private var format: CMVideoFormatDescription?
    private var capture: AsyncStream<CGImage>.Continuation?
    private var decoder: Task<Void, Never>?

    func cancelCapture() {
        decoder?.cancel()
        capture?.finish()
    }

    func captureNextFrame(timeout: Duration = .seconds(3), requestKeyframe: () -> Void) async -> CGImage? {
        guard capture == nil, !Task.isCancelled else { return nil }
        let (stream, sink) = AsyncStream.makeStream(of: CGImage.self)
        capture = sink
        let timer = Task {
            try await Task.sleep(for: timeout)
            sink.finish()
        }
        defer {
            timer.cancel()
            decoder?.cancel()
            decoder = nil
            capture = nil
            sink.finish()
        }
        requestKeyframe()
        var iterator = stream.makeAsyncIterator()
        let image = await iterator.next()
        return Task.isCancelled ? nil : image
    }

    // On macOS 14.0–14.3 the display renderer cannot return its pixel buffer.
    private nonisolated static func decode(_ sample: CMSampleBuffer, into sink: AsyncStream<CGImage>.Continuation) {
        defer { sink.finish() }
        var decoder: VTDecompressionSession?
        guard !Task.isCancelled, let format = sample.formatDescription,
              VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
                  imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &decoder) == noErr,
              let decoder else { return }
        defer { VTDecompressionSessionInvalidate(decoder) }
        _ = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
            status, _, pixels, _, _ in
            guard status == noErr, let pixels else { return }
            var image: CGImage?
            if VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &image) == noErr, let image {
                sink.yield(image)
            }
        }
    }

    func sample(_ unit: H264AccessUnit) -> CMSampleBuffer? {
        if unit.isKeyFrame, let sps = unit.sps, let pps = unit.pps {
            format = Self.formatDescription(sps: sps, pps: pps)
        }
        guard let format else { return nil }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: unit.video.count,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: unit.video.count, flags: 0, blockBufferOut: &block
        ) == noErr, let block else { return nil }
        let copied = unit.video.withUnsafeBytes { bytes -> OSStatus in
            guard let address = bytes.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(with: address, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes.count)
        }
        guard copied == noErr else { return nil }
        var timing = CMSampleTimingInfo(
            duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid
        )
        var size = unit.video.count
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample
        ) == noErr, let sample else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_DisplayImmediately as String] = true
            if !unit.isKeyFrame { attachments.first?[kCMSampleAttachmentKey_NotSync as String] = true }
        }
        if unit.isKeyFrame, let capture, decoder == nil {
            decoder = Task.detached(priority: .userInitiated) { Self.decode(sample, into: capture) }
        }
        return sample
    }

    private static func formatDescription(sps: Data, pps: Data) -> CMVideoFormatDescription? {
        sps.withUnsafeBytes { spsBytes in
            pps.withUnsafeBytes { ppsBytes in
                guard let spsPointer = spsBytes.bindMemory(to: UInt8.self).baseAddress,
                      let ppsPointer = ppsBytes.bindMemory(to: UInt8.self).baseAddress else { return nil }
                let pointers = [spsPointer, ppsPointer]
                let sizes = [spsBytes.count, ppsBytes.count]
                var format: CMVideoFormatDescription?
                guard CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: pointers.count, parameterSetPointers: pointers,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &format
                ) == noErr else { return nil }
                return format
            }
        }
    }
}
#endif
