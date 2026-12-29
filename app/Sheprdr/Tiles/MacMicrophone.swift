#if canImport(CSheprdrRDP)
import AudioToolbox
import AVFoundation
import CoreAudio
import CSheprdrRDP

private enum MacAudioDevices {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func property(_ selector: AudioObjectPropertySelector,
                         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func number(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
        var address = property(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: value))
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : 0
    }

    static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID {
        number(system, selector)
    }

    static func text(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = property(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr,
              let value else { return nil }
        return value.takeRetainedValue() as String
    }

    static func privateAggregate(_ id: AudioDeviceID) -> Bool {
        guard number(id, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeAggregate else { return false }
        var address = property(kAudioAggregateDevicePropertyComposition)
        var value: Unmanaged<CFDictionary>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr,
              let value else { return true }
        let composition = value.takeRetainedValue() as NSDictionary
        return (composition[kAudioAggregateDeviceIsPrivateKey] as? NSNumber)?.boolValue == true
    }

    static var inputs: [MicrophoneDevice] {
        var address = property(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = Array(repeating: AudioDeviceID(0), count: Int(size) / MemoryLayout<AudioDeviceID>.stride)
        let result = ids.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(system, &address, 0, nil, &size, $0.baseAddress!)
        }
        guard result == noErr else { return [] }
        var devices: [MicrophoneDevice] = []
        for id in ids where id != 0 {
            var streams = property(kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput)
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &size) == noErr, size > 0 else { continue }
            if let device = MicrophoneDevice.listedInput(
                id: id, uid: text(id, kAudioDevicePropertyDeviceUID), name: text(id, kAudioObjectPropertyName),
                hidden: number(id, kAudioDevicePropertyIsHidden) != 0, privateAggregate: privateAggregate(id)) {
                devices.append(device)
            }
        }
        return devices
    }
}

@MainActor
final class MacMicrophone: MicrophoneInput {
    private var capture: VoiceCapture?
    var devices: [MicrophoneDevice] { MacAudioDevices.inputs }
    var defaultInputID: AudioDeviceID { MacAudioDevices.defaultDevice(kAudioHardwarePropertyDefaultInputDevice) }
    var authorized: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }
    var running: Bool { capture?.running == true }
    var outputChanged: Bool { capture?.outputChanged == true }
    var statistics: MicrophoneCaptureStats? { capture?.statistics }

    func isConnected(_ device: MicrophoneDevice) -> Bool {
        MacAudioDevices.number(device.id, kAudioDevicePropertyDeviceIsAlive) != 0 &&
            MacAudioDevices.text(device.id, kAudioDevicePropertyDeviceUID) == device.uid
    }

    func requestPermission(_ reply: @escaping @MainActor (Bool) -> Void) {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { allowed in
                Task { @MainActor in reply(allowed) }
            }
        } else {
            reply(authorized)
        }
    }

    nonisolated static func makeVoiceUnit() throws -> AudioUnit {
        var description = AudioComponentDescription(componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_VoiceProcessingIO, componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0, componentFlagsMask: 0)
        var instance: AudioUnit?
        guard let component = AudioComponentFindNext(nil, &description),
              AudioComponentInstanceNew(component, &instance) == noErr, let instance else { throw MicrophoneProblem.capture }
        // DesktopAudio plays through a separate engine. Use the least attenuation
        // available and keep the level steady as speech starts and stops.
        var ducking = AUVoiceIOOtherAudioDuckingConfiguration(mEnableAdvancedDucking: false, mDuckingLevel: .min)
        let size = UInt32(MemoryLayout.size(ofValue: ducking))
        guard AudioUnitSetProperty(instance, kAUVoiceIOProperty_OtherAudioDuckingConfiguration,
                                   kAudioUnitScope_Global, 0, &ducking, size) == noErr else {
            AudioComponentInstanceDispose(instance)
            throw MicrophoneProblem.capture
        }
        return instance
    }

    func start(_ device: MicrophoneDevice, rate: UInt32, sink: @escaping MicrophoneSink) throws {
        guard capture == nil, device.id != 0, devices.contains(device) else { throw MicrophoneProblem.device }
        guard authorized else { throw MicrophoneProblem.permission }
        let output = MacAudioDevices.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
        guard output != 0 else { throw MicrophoneProblem.capture }
        let voice = try VoiceCapture(device: device, output: output, rate: rate, sink: sink)
        try voice.start()
        capture = voice
    }

    func stop() {
        capture?.stop()
        capture = nil
    }

    deinit { capture?.stop() }
}

// Keep voice processing separate from DesktopAudio. Muting the last speaker
// can stop the playback engine without interrupting an active microphone.
private final class VoiceCapture: @unchecked Sendable {
    private let unit: AudioUnit
    private let device: MicrophoneDevice
    private let output: AudioDeviceID
    private let buffers: MicrophoneBuffers<AVAudioPCMBuffer>
    var statistics: MicrophoneCaptureStats { buffers.statistics }
    private let converter: MicrophoneConverter
    private let sink: MicrophoneSink
    private let worker = DispatchQueue(label: "org.sheprdr.microphone", qos: .userInitiated)
    private let wake: DispatchSourceUserDataAdd

    init(device: MicrophoneDevice, output: AudioDeviceID, rate: UInt32, sink: @escaping MicrophoneSink) throws {
        let instance = try MacMicrophone.makeVoiceUnit()
        do {
            var inputID = device.id
            var outputID = output
            let idSize = UInt32(MemoryLayout<AudioDeviceID>.size)
            var format = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            guard AudioUnitSetProperty(instance, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global,
                                       1, &inputID, idSize) == noErr,
                  AudioUnitSetProperty(instance, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global,
                                       0, &outputID, idSize) == noErr,
                  AudioUnitGetProperty(instance, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input,
                                       1, &format, &size) == noErr,
                  format.mSampleRate > 0,
                  let source = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: format.mSampleRate,
                                             channels: 1, interleaved: true),
                  AudioUnitSetProperty(instance, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output,
                                       1, source.streamDescription, size) == noErr,
                  AudioUnitSetProperty(instance, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input,
                                       0, source.streamDescription, size) == noErr else { throw MicrophoneProblem.capture }
            converter = try MicrophoneConverter(source: source, rate: rate)
            buffers = MicrophoneBuffers(try (0..<4).map { _ in
                guard let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 8192) else {
                    throw MicrophoneProblem.capture
                }
                return buffer
            })
        } catch {
            AudioComponentInstanceDispose(instance)
            throw error
        }
        unit = instance
        self.device = device
        self.output = output
        self.sink = sink
        wake = DispatchSource.makeUserDataAddSource(queue: worker)
        wake.setEventHandler { [weak self] in self?.drain() }
        wake.activate()
    }

    private var selectedInput: Bool {
        var current: AudioDeviceID = 0
        var size = UInt32(MemoryLayout.size(ofValue: current))
        return AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global,
                                    1, &current, &size) == noErr && current == device.id
    }

    var outputChanged: Bool {
        MacAudioDevices.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) != output
    }

    var running: Bool {
        var started: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: started))
        return !wake.isCancelled && selectedInput &&
            AudioUnitGetProperty(unit, kAudioOutputUnitProperty_IsRunning, kAudioUnitScope_Global,
                                 0, &started, &size) == noErr && started != 0
    }

    func start() throws {
        let context = Unmanaged.passUnretained(self).toOpaque()
        var input = AURenderCallbackStruct(inputProc: { context, flags, stamp, _, frames, _ in
            let voice = Unmanaged<VoiceCapture>.fromOpaque(context).takeUnretainedValue()
            return voice.render(flags, stamp, frames)
        }, inputProcRefCon: context)
        // The system output supplies the echo reference. Never play the mic back.
        var silence = AURenderCallbackStruct(inputProc: { _, flags, _, _, _, data in
            flags.pointee.insert(.unitRenderAction_OutputIsSilence)
            if let data {
                for buffer in UnsafeMutableAudioBufferListPointer(data) {
                    if let bytes = buffer.mData { memset(bytes, 0, Int(buffer.mDataByteSize)) }
                }
            }
            return noErr
        }, inputProcRefCon: context)
        let size = UInt32(MemoryLayout<AURenderCallbackStruct>.size)
        guard AudioUnitSetProperty(unit, kAudioOutputUnitProperty_SetInputCallback,
                                   kAudioUnitScope_Global, 1, &input, size) == noErr,
              AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback,
                                   kAudioUnitScope_Input, 0, &silence, size) == noErr,
              AudioUnitInitialize(unit) == noErr, selectedInput, AudioOutputUnitStart(unit) == noErr else {
            stop()
            throw MicrophoneProblem.capture
        }
    }

    private func render(_ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
                        _ stamp: UnsafePointer<AudioTimeStamp>, _ frames: UInt32) -> OSStatus {
        guard frames > 0, !wake.isCancelled else { return noErr }
        var result: OSStatus = noErr
        let ready = buffers.offer(at: sheprdr_rdp_clock_ms(), frames: frames) { buffer in
            guard frames <= buffer.frameCapacity else { result = kAudioUnitErr_TooManyFramesToProcess; return false }
            buffer.frameLength = frames
            result = AudioUnitRender(unit, flags, stamp, 1, frames, buffer.mutableAudioBufferList)
            return result == noErr
        }
        if result != noErr { wake.cancel() }
        if ready { wake.add(data: 1) }
        return result
    }

    private func drain() {
        while !wake.isCancelled {
            let consumed = buffers.take(at: sheprdr_rdp_clock_ms()) { pcm, time in
                guard selectedInput, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
                    wake.cancel()
                    return
                }
                do {
                    try converter.convert(pcm) { samples in
                        if !wake.isCancelled { sink(samples, time) }
                    }
                } catch { wake.cancel() }
            }
            if !consumed { break }
        }
    }

    func stop() {
        wake.cancel()
        AudioOutputUnitStop(unit)
        worker.sync {}
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
    }
}
#endif
