#if canImport(CSheprdrRDP)
import AVFoundation
import CSheprdrRDP
import VideoToolbox

@MainActor
final class MacCamera: CameraInput {
    private let queue = DispatchQueue(label: "Sheprdr.camera", qos: .userInitiated)
    private var current: CameraCapture?
    private(set) var previewLayer: AVCaptureVideoPreviewLayer?

    var devices: [CameraDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video, position: .unspecified).devices.map { CameraDevice(uid: $0.uniqueID, name: $0.localizedName) }
    }

    var defaultUID: String? { AVCaptureDevice.default(for: .video)?.uniqueID }
    var authorized: Bool { AVCaptureDevice.authorizationStatus(for: .video) == .authorized }
    func isConnected(_ device: CameraDevice) -> Bool { AVCaptureDevice(uniqueID: device.uid)?.isConnected == true }

    func requestPermission(_ reply: @escaping @MainActor (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .video) { allowed in
            Task { @MainActor in reply(allowed) }
        }
    }

    func start(_ device: CameraDevice, quality: CameraQuality, feed: CameraFeed?,
               failure: @escaping @MainActor (CameraProblem) -> Void) {
        stop()
        let capture = CameraCapture(queue: queue, quality: quality, feed: feed, failure: failure)
        current = capture
        if feed == nil { previewLayer = AVCaptureVideoPreviewLayer(session: capture.session) }
        queue.async { capture.start(device) }
    }

    func stop() {
        guard let capture = current else { return }
        current = nil
        previewLayer?.removeFromSuperlayer()
        previewLayer = nil
        capture.cancel()
    }
}

// Start and stop all sessions on the same queue. A move must finish
// releasing the first camera before opening its replacement.
private final class CameraCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue: DispatchQueue
    private let quality: CameraQuality
    private let feed: CameraFeed?
    private let failure: @MainActor (CameraProblem) -> Void
    private let lock = NSLock()
    private var cancelled = false
    private var stopped: Bool { lock.withLock { cancelled } }
    private var encoder: VTCompressionSession?
    private var cadence: CameraCadence
    private let output = AVCaptureVideoDataOutput()

    init(queue: DispatchQueue, quality: CameraQuality, feed: CameraFeed?,
         failure: @escaping @MainActor (CameraProblem) -> Void) {
        self.queue = queue
        self.quality = quality
        self.feed = feed
        self.failure = failure
        cadence = CameraCadence(quality: quality)
    }

    func cancel() {
        lock.withLock { cancelled = true }
        queue.async { self.close() }
    }

    private func close() {
        NotificationCenter.default.removeObserver(self)
        output.setSampleBufferDelegate(nil, queue: nil)
        if session.isRunning { session.stopRunning() }
        if let encoder { VTCompressionSessionInvalidate(encoder) }
        encoder = nil
    }

    private func fail(_ problem: CameraProblem) {
        guard !stopped else { return }
        cancel()
        Task { @MainActor [failure] in failure(problem) }
    }

    @objc private func interrupted(_ notification: Notification) {
        queue.async { self.fail(.capture) }
    }

    private var active: Bool {
        guard !stopped else { return false }
        guard let feed else { return true }
        return sheprdr_media_status(feed.route.raw, SHEPRDR_CAMERA).capture == feed.capture
    }

    func start(_ device: CameraDevice) {
        guard active else { return }
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return fail(.permission) }
        guard let camera = AVCaptureDevice(uniqueID: device.uid), camera.isConnected,
              camera.hasMediaType(.video) else { return fail(.device) }
        guard let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) else { return fail(.capture) }
        session.addInput(input)
        let preset: AVCaptureSession.Preset = quality == .high ? .hd1920x1080 : .hd1280x720
        if session.canSetSessionPreset(preset) {
            session.sessionPreset = preset
        } else if quality == .low && session.canSetSessionPreset(.medium) {
            session.sessionPreset = .medium
        } else {
            return fail(.format)
        }
        if feed != nil {
            guard session.canAddOutput(output) else { return fail(.capture) }
            session.addOutput(output)
            let nv12 = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            if output.availableVideoPixelFormatTypes.contains(nv12) {
                output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: nv12]
            }
            output.alwaysDiscardsLateVideoFrames = true
            guard let encoder = Self.makeEncoder(quality) else { return fail(.encoder) }
            self.encoder = encoder
            output.setSampleBufferDelegate(self, queue: queue)
        }
        for event in [AVCaptureSession.runtimeErrorNotification, AVCaptureSession.wasInterruptedNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(interrupted(_:)), name: event, object: session)
        }
        guard active else { return }
        session.startRunning()
        if !session.isRunning { fail(.capture) }
    }

    private static func makeEncoder(_ quality: CameraQuality) -> VTCompressionSession? {
        let format = quality.format
        let spec = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary
        var created: VTCompressionSession?
        guard VTCompressionSessionCreate(allocator: nil, width: Int32(format.width), height: Int32(format.height),
            codecType: kCMVideoCodecType_H264, encoderSpecification: spec, imageBufferAttributes: nil,
            compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &created) == noErr,
              let encoder = created else { return nil }
        var properties: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_Baseline_AutoLevel,
            kVTCompressionPropertyKey_ExpectedFrameRate: format.fps,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: format.fps * 2,
            kVTCompressionPropertyKey_AverageBitRate: quality == .high ? 4_000_000 : quality == .balanced ? 2_000_000 : 600_000
        ]
        // The medium fallback for Low can supply a 4:3 camera image.
        if quality == .low {
            properties[kVTCompressionPropertyKey_PixelTransferProperties] = [
                kVTPixelTransferPropertyKey_ScalingMode: kVTScalingMode_Letterbox
            ] as CFDictionary
        }
        var hardware: CFTypeRef?
        guard VTSessionSetProperties(encoder, propertyDictionary: properties as CFDictionary) == noErr,
              VTCompressionSessionPrepareToEncodeFrames(encoder) == noErr,
              VTSessionCopyProperty(encoder, key: kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder,
                                    allocator: nil, valueOut: &hardware) == noErr,
              hardware as? Bool == true else {
            VTCompressionSessionInvalidate(encoder)
            return nil
        }
        return encoder
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !stopped, let feed, let encoder, let image = CMSampleBufferGetImageBuffer(sample) else { return }
        let recorded = sheprdr_rdp_clock_ms()
        guard cadence.begin(at: recorded, ready: feed.wantsFrame) else { return }
        let sequence = cadence.sequence
        let properties = cadence.forceKeyframe ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let timestamp = CMSampleBufferGetPresentationTimeStamp(sample)
        let result = VTCompressionSessionEncodeFrame(encoder, imageBuffer: image,
            presentationTimeStamp: timestamp, duration: .invalid,
            frameProperties: properties, infoFlagsOut: nil) { [weak self] status, flags, compressed in
            self?.queue.async { [weak self] in
                guard let self, !self.stopped else { return }
                guard status == noErr else { return self.fail(.encoder) }
                if flags.contains(.frameDropped) { return self.cadence.finish(sequence, delivered: false) }
                guard let compressed, let picture = CameraPicture(sample: compressed) else { return self.fail(.encoder) }
                let sent = feed.submit(picture, sequence: sequence, recorded: recorded)
                self.cadence.finish(sequence, delivered: sent)
            }
        }
        guard result == noErr else { return fail(.encoder) }
        // Draining every frame forces all keyframes on Intel. Drain only stalled
        // output, before the bridge discards pictures at 250 ms.
        queue.asyncAfter(deadline: .now() + .milliseconds(200)) { [weak self] in
            guard let self, !self.stopped, self.cadence.pending.contains(sequence), let encoder = self.encoder else { return }
            if VTCompressionSessionCompleteFrames(encoder, untilPresentationTimeStamp: timestamp) != noErr {
                self.fail(.encoder)
            }
        }
    }
}

private extension CameraPicture {
    init?(sample: CMSampleBuffer) {
        guard let block = CMSampleBufferGetDataBuffer(sample),
              let format = CMSampleBufferGetFormatDescription(sample) else { return nil }
        let size = CMBlockBufferGetDataLength(block)
        guard size > 0, size <= Int(SHEPRDR_MEDIA_MAX_VIDEO_BYTES) else { return nil }
        var bytes = Data(count: size)
        let result = bytes.withUnsafeMutableBytes { buffer in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: buffer.baseAddress!)
        }
        var count = 0
        var lengthSize: Int32 = 0
        guard result == noErr, CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: 0,
            parameterSetPointerOut: nil, parameterSetSizeOut: nil, parameterSetCountOut: &count,
            nalUnitHeaderLengthOut: &lengthSize) == noErr else { return nil }
        var sets: [Data] = []
        for index in 0..<count {
            var pointer: UnsafePointer<UInt8>?
            var length = 0
            guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: index,
                parameterSetPointerOut: &pointer, parameterSetSizeOut: &length, parameterSetCountOut: nil,
                nalUnitHeaderLengthOut: nil) == noErr, let pointer else { return nil }
            sets.append(Data(bytes: pointer, count: length))
        }
        self.init(avcc: bytes, lengthSize: Int(lengthSize), parameterSets: sets)
    }
}
#endif
