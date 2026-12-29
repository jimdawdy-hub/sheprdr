#if canImport(CSheprdrRDP)
import CSheprdrRDP
import Foundation
import Testing
@testable import SheprdrCompanion

@MainActor
final class TestMicrophone: MicrophoneInput {
    let builtIn = MicrophoneDevice(id: 7, uid: "internal", name: "Built-in")
    let usb = MicrophoneDevice(id: 8, uid: "external", name: "USB")
    private var attached: [MicrophoneDevice] { unplugged ? [usb] : [builtIn, usb] }
    var deviceLists = 0
    var devices: [MicrophoneDevice] {
        deviceLists += 1
        return attached
    }
    func isConnected(_ device: MicrophoneDevice) -> Bool { attached.contains(device) }
    var defaultInputID: UInt32 = 7
    var unplugged = false
    var authorized = true
    var requests: [@MainActor (Bool) -> Void] = []
    var starts: [(UInt32, UInt32, MicrophoneSink)] = []
    var runningAfterStart = true
    var stops = 0
    var running = false
    var outputChanged = false
    var statistics: MicrophoneCaptureStats?
    var fail = false

    func requestPermission(_ reply: @escaping @MainActor (Bool) -> Void) {
        requests.append(reply)
    }

    func start(_ device: MicrophoneDevice, rate: UInt32, sink: @escaping MicrophoneSink) throws {
        if fail { throw MicrophoneProblem.capture }
        #expect(!running)
        starts.append((device.id, rate, sink))
        running = runningAfterStart
    }

    func stop() {
        if running { stops += 1 }
        running = false
    }
}

@MainActor
struct MicrophoneSharingTests {
    private let mic = SHEPRDR_MICROPHONE

    @Test func systemDefaultMeansTheMacSelectionEvenWhenItIsNotFirstOrDisappears() throws {
        let suite = "Sheprdr-mic-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let input = TestMicrophone()
        let sharing = MicrophoneSharing(input: input, defaults: defaults)
        input.defaultInputID = input.usb.id
        #expect(sharing.device(for: nil) == input.usb)
        input.defaultInputID = 0
        #expect(sharing.device(for: "office") == nil)
        sharing.select(input.builtIn, for: "office")
        #expect(sharing.device(for: "office") == input.builtIn)
    }

    @Test func microphonePickerExcludesHiddenOrPrivateVoiceProcessingDevices() {
        func candidate(hidden: Bool, privateAggregate: Bool) -> MicrophoneDevice? {
            MicrophoneDevice.listedInput(id: 17, uid: "aggregate", name: "Studio",
                                         hidden: hidden, privateAggregate: privateAggregate)
        }
        #expect(candidate(hidden: false, privateAggregate: true) == nil)
        #expect(candidate(hidden: true, privateAggregate: false) == nil)
        #expect(candidate(hidden: false, privateAggregate: false)?.uid == "aggregate")
    }

    @Test func converterThatReadItsClockBeforeEnqueueCanRetryTheSameBuffer() {
        let queue = MicrophoneBuffers([NSObject()])
        #expect(queue.offer(at: 101) { _ in true })
        var received: [UInt64] = []
        #expect(!queue.take(at: 100) { _, time in received.append(time) })
        #expect(queue.take(at: 102) { _, time in received.append(time) })
        #expect(received == [101])
    }

    @Test func captureDiagnosticsCountBusyFullAndExpiredCallbacksWithoutBlocking() {
        let queue = MicrophoneBuffers([NSObject()])
        let accepted = queue.offer(at: 10, frames: 4096) { _ in
            #expect(!queue.offer(at: 11, frames: 128) { _ in true })
            return true
        }
        #expect(accepted)
        #expect(!queue.offer(at: 20, frames: 512) { _ in true })
        #expect(queue.take(at: 110) { _, _ in Issue.record("Expired callback was converted") })
        #expect(queue.offer(at: 111, frames: 128) { _ in true })
        let stats = queue.statistics
        #expect(stats.frames == 128 && stats.largest == 4096)
        #expect(stats.dropped == 3)
    }

    @Test func captureBuffersAreBoundedAndNeverReuseAFrameDuringConversion() {
        final class Buffer { var value = 0 }
        let queue = MicrophoneBuffers([Buffer(), Buffer()])
        #expect(queue.offer(at: 20) { $0.value = 1; return true })
        #expect(queue.offer(at: 24) { $0.value = 2; return true })
        var output: [Int] = []
        let consumed = queue.take(at: 30) { first, time in
            #expect(time == 20)
            #expect(!queue.offer(at: 32) { $0.value = 3; return true })
            output.append(first.value)
        }
        #expect(consumed)
        #expect(queue.offer(at: 40) { $0.value = 4; return true })
        #expect(queue.take(at: 124) { _, _ in Issue.record("Expired audio reached the converter") })
        #expect(queue.take(at: 125) { buffer, _ in output.append(buffer.value) })
        #expect(!queue.offer(at: 130) { _ in false })
        #expect(!queue.take(at: 130) { _, _ in Issue.record("Empty queue returned audio") })
        #expect(output == [1, 4])
    }

    @Test func optionalStopsRespectTheOwnerAndNeverRestoreAGrant() throws {
        let suite = "Sheprdr-mic-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let input = TestMicrophone()
        let sharing = MicrophoneSharing(input: input, defaults: defaults)
        let route = try #require(sharing.connect("office", generation: 1))
        sharing.share(route, label: "Office", device: input.builtIn) { _ in true }
        sharing.focusChanged(to: "other")
        sharing.visibilityChanged(for: "office", visible: false)
        #expect(sharing.owner == "office")
        sharing.stopOnFocusLoss = true
        sharing.focusChanged(to: "office")
        #expect(sharing.owner == "office")
        sharing.focusChanged(to: "other")
        input.requests[0](true)
        #expect(sharing.owner == nil)
        sharing.share(route, label: "Office", device: input.builtIn) { _ in true }
        input.requests[1](true)
        sharing.stopWhenHidden = true
        sharing.visibilityChanged(for: "other", visible: false)
        sharing.visibilityChanged(for: "office", visible: true)
        #expect(sharing.state == .ready)
        sharing.visibilityChanged(for: "office", visible: false)
        sharing.visibilityChanged(for: "office", visible: true)
        #expect(sharing.owner == nil)
        let reopened = MicrophoneSharing(input: input, defaults: defaults)
        #expect(reopened.stopOnFocusLoss && reopened.stopWhenHidden && reopened.owner == nil)
    }

    @Test func editingAnActiveDeviceStopsWithoutMovingAnExistingGrant() throws {
        let suite = "Sheprdr-mic-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let input = TestMicrophone()
        let sharing = MicrophoneSharing(input: input, defaults: defaults)
        let route = try #require(sharing.connect("office", generation: 1))
        sharing.startTest(input.builtIn) { _ in }
        input.requests[0](true)
        sharing.select(input.usb, for: nil)
        #expect(!input.running && !sharing.testing)
        sharing.share(route, label: "Office", device: input.usb) { _ in true }
        input.requests[1](true)
        sharing.select(input.builtIn, for: "other")
        #expect(sharing.owner == "office")
        sharing.select(input.builtIn, for: "office")
        #expect(sharing.owner == nil && input.requests.count == 2)
        #expect(sheprdr_media_status(route.raw, mic).grant == 0)
    }

    @Test func diagnosticsShowPermissionAndTheNegotiatedInputOnlyForItsDesktop() throws {
        let input = TestMicrophone()
        let sharing = MicrophoneSharing(input: input)
        let route = try #require(sharing.connect("office", generation: 1))
        let other = try #require(sharing.connect("laptop", generation: 1))
        input.authorized = false
        #expect(sharing.diagnostics(for: nil).contains("access not granted"))
        input.authorized = true
        sharing.share(route, label: "Office", device: input.usb) { _ in true }
        input.requests[0](true)
        #expect(sheprdr_media_guest_open_microphone(route.raw, 44100, 2048) != 0)
        sharing.refresh()
        input.statistics = MicrophoneCaptureStats(frames: 512, largest: 4096, dropped: 3)
        let message = sharing.diagnostics(for: route)
        #expect(message.contains("USB") && message.contains("44100 Hz") && message.contains("2048 frames"))
        #expect(message.contains("512 frames") && message.contains("peak 4096") && message.contains("3 callbacks dropped"))
        #expect(!sharing.diagnostics(for: other).contains("peak 4096"))
        #expect(!sharing.diagnostics(for: other).contains("44100 Hz"))
        #expect(!message.contains(input.usb.uid))
        sharing.stop()
        sheprdr_media_microphone_failed(route.raw)
        #expect(sharing.diagnostics(for: route).contains("unavailable"))
    }

    @Test func microphoneShortcutsStayLocalAndCanBeCleared() throws {
        let suite = "Sheprdr-mic-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sharing = MicrophoneSharing(input: TestMicrophone(), defaults: defaults)
        #expect(sharing.shortcuts.isEmpty)
        sharing.shortcuts = [.stopAll: "ctrl+cmd+m", .share: ""]
        let reopened = MicrophoneSharing(input: TestMicrophone(), defaults: defaults)
        #expect(reopened.shortcuts == [.stopAll: "ctrl+cmd+m"])
        reopened.shortcuts = [:]
        #expect(sharing.shortcuts.isEmpty)
    }

    @Test func localMeterIsExclusiveAndClosingItCancelsAnOutstandingPrompt() async throws {
        let input = TestMicrophone()
        let sharing = MicrophoneSharing(input: input)
        let desktop = try #require(sharing.connect("office", generation: 1))
        #expect(sheprdr_media_guest_open_microphone(desktop.raw, 44100, 441) != 0)
        var levels: [Double] = []
        sharing.startTest(input.usb) { levels.append($0) }
        #expect(sharing.testing && !input.running)
        sharing.stopTest()
        input.requests[0](true)
        #expect(input.starts.isEmpty)
        sharing.startTest(input.usb) { levels.append($0) }
        input.requests[1](true)
        let test = try #require(input.starts.first?.2)
        [Int16(0), -16384].withUnsafeBufferPointer { test($0, 100) }
        await Task.yield()
        #expect(levels.last == 0.5 && sheprdr_media_status(desktop.raw, mic).grant == 0)
        sharing.stopTest()
        #expect(!input.running && !sharing.testing)
        sharing.share(desktop, label: "Office", device: input.builtIn) { _ in true }
        input.requests[2](true)
        sharing.startTest(input.usb) { levels.append($0) }
        sharing.stopTest()
        #expect(input.requests.count == 3 && sharing.owner == "office" && input.running)
        [Int16.max].withUnsafeBufferPointer { test($0, 101) }
        await Task.yield()
        #expect(levels == [0.5])
        sharing.stop()
    }

    @Test func localMeterImmediatelyVerifiesItsSelectedInputAfterStart() {
        let input = TestMicrophone()
        input.runningAfterStart = false
        let sharing = MicrophoneSharing(input: input)
        var problems: [MicrophoneProblem] = []
        sharing.onProblem = { problems.append($0) }
        sharing.startTest(input.usb) { _ in Issue.record("Unexpected meter level") }
        input.requests[0](true)
        #expect(!sharing.testing && problems == [.capture])
    }

    @Test func localMeterStopsAfterDenialOrLossOfItsSelectedDevice() async throws {
        let input = TestMicrophone()
        let sharing = MicrophoneSharing(input: input)
        var problems: [MicrophoneProblem] = []
        sharing.onProblem = { problems.append($0) }
        sharing.startTest(input.builtIn) { _ in }
        input.requests[0](false)
        #expect(!sharing.testing && input.starts.isEmpty && problems == [.permission])

        input.unplugged = true
        sharing.startTest(input.builtIn) { _ in }
        input.requests[1](true)
        #expect(!sharing.testing && input.starts.isEmpty && problems.last == .device)

        input.unplugged = false
        sharing.startTest(input.builtIn) { _ in }
        input.requests[2](true)
        try #require(sharing.testing && input.running)
        input.unplugged = true
        for _ in 0..<100 where sharing.testing { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!sharing.testing && !input.running && input.starts.count == 1)
        #expect(problems == [.permission, .device, .device])
    }

    @Test func guestOpeningAndClosingDrivesCaptureEvenWithoutDisplayUpdates() async throws {
        let input = TestMicrophone()
        let sharing = MicrophoneSharing(input: input)
        let remote = try #require(sharing.connect("covered", generation: 1))
        sharing.share(remote, label: "Covered", device: input.usb) { _ in true }
        defer { sharing.stop() }
        input.requests[0](true)
        #expect(sharing.state == .ready && !input.running)
        let open = sheprdr_media_guest_open_microphone(remote.raw, 44100, 441)
        for _ in 0..<100 where !input.running { try await Task.sleep(for: .milliseconds(10)) }
        try #require(input.running)
        #expect(sheprdr_media_guest_close(remote.raw, mic, open))
        for _ in 0..<100 where input.running { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!input.running && sharing.state == .ready && input.stops == 1)
    }

    @Test func refreshChecksOnlyTheChosenInputAndStillDetectsUnplugging() throws {
        let input = TestMicrophone()
        let sharing = MicrophoneSharing(input: input)
        let route = try #require(sharing.connect("office", generation: 1))
        try #require(sheprdr_media_guest_open_microphone(route.raw, 44100, 441) != 0)
        sharing.share(route, label: "Office", device: input.builtIn) { _ in true }
        input.requests[0](true)
        try #require(input.running)
        let initial = input.deviceLists
        for _ in 0..<20 { sharing.refresh() }
        input.unplugged = true
        sharing.refresh()
        #expect(input.deviceLists == initial)
        #expect(!input.running && sharing.state == .off)
    }

    @Test func changingTheMacOutputExplainsWhySharingStopped() throws {
        let input = TestMicrophone()
        let sharing = MicrophoneSharing(input: input)
        let route = try #require(sharing.connect("office", generation: 1))
        try #require(sheprdr_media_guest_open_microphone(route.raw, 44100, 441) != 0)
        var problems: [MicrophoneProblem] = []
        sharing.onProblem = { problems.append($0) }
        sharing.share(route, label: "Office", device: input.usb) { _ in true }
        input.requests[0](true)
        try #require(input.running)
        input.outputChanged = true
        sharing.refresh()
        #expect(!input.running && sharing.state == .off)
        #expect(problems == [.outputChanged])
        input.outputChanged = false
        sharing.refresh()
        #expect(input.starts.count == 1 && sheprdr_media_status(route.raw, mic).grant == 0)
    }

    @Test func inputStopsOrChannelFailsReleaseOnlyTheCurrentShareAndNotifyTheUI() throws {
        let input = TestMicrophone()
        let sharing = MicrophoneSharing(input: input)
        let office = try #require(sharing.connect("office", generation: 1))
        #expect(sheprdr_media_guest_open_microphone(office.raw, 44100, 441) != 0)
        var problems: [MicrophoneProblem] = []
        var states: [MicrophoneSharing.State] = []
        sharing.onProblem = { problems.append($0) }
        sharing.onChange = { [weak sharing] in states.append(sharing?.state ?? .off) }
        for attempt in 0..<2 {
            sharing.share(office, label: "Office", device: input.builtIn) { _ in true }
            input.requests[attempt](true)
            #expect(sharing.destination == "Office")
            if attempt == 0 { input.running = false }
            else { sheprdr_media_microphone_failed(office.raw) }
            sharing.refresh()
            #expect(sharing.state == .off && !input.running && sharing.destination == nil)
        }
        #expect(problems == [.capture, .channel])
        #expect(states == [.waiting, .capturing, .off, .waiting, .capturing, .off])
    }

    @Test func aMissingPreferredMicrophoneNeverFallsBackToAnotherSource() throws {
        let suite = "Sheprdr-mic-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let input = TestMicrophone()
        let sharing = MicrophoneSharing(input: input, defaults: defaults)
        #expect(sharing.device(for: "first") == input.builtIn)
        sharing.select(input.usb, for: nil)
        sharing.select(input.builtIn, for: "second")
        let restored = MicrophoneSharing(input: input, defaults: defaults)
        #expect(restored.device(for: "first") == input.usb)
        #expect(restored.device(for: "second") == input.builtIn)
        input.unplugged = true
        #expect(restored.device(for: "second") == nil)
        restored.select(nil, for: "second")
        #expect(restored.device(for: "second") == input.usb)
        #expect(input.requests.isEmpty && !input.running)
    }

    @Test func preparingNewConnectionsIsOptInAndNeverSavesPermission() throws {
        let suite = "Sheprdr-mic-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let input = TestMicrophone()
        let sharing = MicrophoneSharing(input: input, defaults: defaults)
        #expect(sharing.routeForConnection("office", generation: 1) == nil)
        sharing.enabled = true
        let route = try #require(sharing.routeForConnection("office", generation: 2))
        #expect(sheprdr_media_status(route.raw, mic).state == SHEPRDR_MEDIA_OFF)
        #expect(input.requests.isEmpty)
        sharing.share(route, label: "Office", device: input.builtIn) { _ in true }
        input.requests[0](true)
        let next = MicrophoneSharing(input: TestMicrophone(), defaults: defaults)
        #expect(next.enabled && next.owner == nil && next.state == .off)
        sharing.enabled = false
        #expect(sharing.state == .off && sheprdr_media_status(route.raw, mic).grant == 0)
        #expect(sharing.routeForConnection("other", generation: 3) == nil)
    }

    private func openCapture(rate: UInt32 = 44100, frames: UInt32) throws
        -> (MicrophoneSharing, MicrophoneRoute, UInt64, MicrophoneSink) {
        let input = TestMicrophone()
        let sharing = MicrophoneSharing(input: input)
        let route = try #require(sharing.connect("desktop", generation: 1))
        route.submit = { [weak route] capture, samples, time in
            guard let route else { return }
            #expect(samples.count <= Int(rate / 10))
            #expect(sheprdr_media_submit(route.raw, SHEPRDR_MICROPHONE, capture, samples.baseAddress,
                                          samples.count * 2, time))
        }
        try #require(sheprdr_media_guest_open_microphone(route.raw, rate, frames) != 0)
        sharing.share(route, label: "Desktop", device: input.usb) { _ in true }
        input.requests[0](true)
        let deliver = try #require(input.starts.first?.2)
        return (sharing, route, sheprdr_media_status(route.raw, mic).capture, deliver)
    }

    @Test(arguments: [441, 2048])
    func delayedWorkerExpiresOnlyTheOldFragmentOfALargeCallback(frames: Int) throws {
        let (sharing, route, capture, deliver) = try openCapture(frames: UInt32(frames))
        defer { sharing.stop() }
        var packet = [Int16](repeating: 0, count: frames)
        // 4096 hardware frames arrive every 85 ms. The worker runs 15 ms later.
        for i in 0..<4 {
            let time = UInt64(100 + 85 * i)
            let chunk = [Int16](repeating: Int16(i + 1), count: 3763)
            chunk.withUnsafeBufferPointer { deliver($0, time) }
            var received = 0
            while sheprdr_media_take(route.raw, mic, capture, &packet, frames * 2, time + 15) != 0 {
                #expect(packet.allSatisfy { $0 == Int16(i + 1) })
                received += 1
            }
            #expect(received == chunk.count / frames)
        }
    }

    @Test func stalePartialPacketCannotDisplaceTheNewest100Milliseconds() throws {
        let (sharing, route, capture, deliver) = try openCapture(frames: 2048)
        defer { sharing.stop() }
        [Int16](repeating: -1, count: 2047).withUnsafeBufferPointer { deliver($0, 100) }
        let samples = (0..<5000).map { Int16($0) }
        samples.withUnsafeBufferPointer { deliver($0, 200) }
        #expect(sharing.diagnostics(for: route).contains("2047 samples discarded"))
        var packet = [Int16](repeating: 0, count: 2048)
        for start in [590, 590 + 2048] {
            try #require(sheprdr_media_take(route.raw, mic, capture, &packet, 4096, 201) == 4096)
            #expect(packet.first == samples[start])
            #expect(packet.last == samples[start + 2047])
        }
    }

    @Test func maximumGuestPacketKeepsFreshOverlapAndExpiresOnlyStaleSamples() throws {
        let (sharing, route, capture, deliver) = try openCapture(rate: 48000, frames: 4800)
        defer { sharing.stop() }
        var packet = [Int16](repeating: 0, count: 4800)
        var firstSamples: [Int16] = []
        for i in 0..<29 {
            let time = UInt64(i * 512 / 48)
            let samples = (0..<512).map { Int16(truncatingIfNeeded: i * 512 + $0) }
            samples.withUnsafeBufferPointer { deliver($0, time) }
            if sheprdr_media_take(route.raw, mic, capture, &packet, 9600, time) != 0 {
                firstSamples.append(packet[0])
            }
        }
        // The second packet starts inside the first burst's final callback.
        // The next 128 samples arrived at 192 ms and are stale at 298 ms.
        #expect(firstSamples == [0, 4800, 9728])
        #expect(sheprdr_media_status(route.raw, mic).discarded_samples == 128)
    }

    @Test func largeMacCallbacksWakeTheWindowsReceiverOncePerBurst() throws {
        final class Bursts: @unchecked Sendable {
            var sizes: [Int] = []
            var times: [UInt64] = []
        }
        let bursts = Bursts()
        let input = TestMicrophone()
        let sharing = MicrophoneSharing(input: input)
        let route = try #require(sharing.connect("windows", generation: 1))
        route.submit = { _, samples, time in
            bursts.sizes.append(samples.count)
            bursts.times.append(time)
        }
        #expect(sheprdr_media_guest_open_microphone(route.raw, 44100, 441) != 0)
        sharing.share(route, label: "Windows", device: input.usb) { _ in true }
        defer { sharing.stop() }
        input.requests[0](true)
        let deliver = try #require(input.starts.first?.2)
        let chunk = [Int16](repeating: 1, count: 3763)
        for time: UInt64 in [100, 185, 270] {
            chunk.withUnsafeBufferPointer { deliver($0, time) }
        }
        #expect(bursts.sizes == [3763, 3763, 3763])
        #expect(bursts.times == [100, 185, 270])
    }

    @Test func largeMacCallbacksKeepTheUnfinishedXrdpPacket() throws {
        let (sharing, route, capture, deliver) = try openCapture(frames: 2048)
        defer { sharing.stop() }
        var sent: [Int16] = [], received: [Int16] = []
        var packet = [Int16](repeating: 0, count: 2048)
        // A 4096-frame callback at 48 kHz becomes about 3763 samples at 44.1 kHz.
        for i in 0..<32 {
            let now = UInt64(i * 4096 / 48)
            let chunk = (0..<3763).map { Int16(truncatingIfNeeded: sent.count + $0) }
            sent.append(contentsOf: chunk)
            chunk.withUnsafeBufferPointer { deliver($0, now) }
            while sheprdr_media_take(route.raw, mic, capture, &packet, 4096, now) != 0 {
                received.append(contentsOf: packet)
            }
        }
        #expect(received.count == sent.count / 2048 * 2048)
        #expect(received.elementsEqual(sent.prefix(received.count)))
    }

    @Test func grantAndGuestOpenAreBothRequiredAndOldCallbacksCannotResume() throws {
        let input = TestMicrophone()
        let sharing = MicrophoneSharing(input: input)
        let office = try #require(sharing.connect("office", generation: 1))
        let other = try #require(sharing.connect("other", generation: 2))
        office.submit = { [weak office] capture, samples, time in
            guard let office else { return }
            _ = sheprdr_media_submit(office.raw, SHEPRDR_MICROPHONE, capture,
                                     samples.baseAddress, samples.count * 2, time)
        }
        let open = sheprdr_media_guest_open_microphone(office.raw, 44100, 441)
        sharing.refresh()
        #expect(input.requests.isEmpty && !input.running)
        sharing.share(office, label: "Office", device: input.builtIn) { $0 == nil }
        #expect(sharing.state == .waiting && !input.running)
        sharing.stop()
        input.requests[0](true)
        #expect(sharing.state == .off && input.starts.isEmpty)
        sharing.share(office, label: "Office", device: input.builtIn) { _ in true }
        input.requests[1](true)
        #expect(sharing.state == .capturing && sharing.owner == "office")
        #expect(input.starts.count == 1 && input.starts[0].1 == 44100)
        let stale = input.starts[0].2
        #expect(sheprdr_media_guest_close(office.raw, mic, open))
        sharing.refresh()
        #expect(input.stops == 1 && sharing.state == .ready)
        #expect(sheprdr_media_guest_open_microphone(office.raw, 16000, 160) != 0)
        sharing.refresh()
        #expect(input.starts.count == 2 && input.starts[1].1 == 16000)
        let bytes = [Int16](repeating: 17, count: 160)
        let capture = sheprdr_media_status(office.raw, mic).capture
        var output = [Int16](repeating: 0, count: 160)
        bytes.withUnsafeBufferPointer { stale($0, 100) }
        #expect(sheprdr_media_take(office.raw, mic, capture, &output, 320, 101) == 0)
        bytes.withUnsafeBufferPointer { input.starts[1].2($0, 101) }
        #expect(sheprdr_media_take(office.raw, mic, capture, &output, 320, 102) == 320)
        #expect(output == bytes)
        #expect(sheprdr_media_status(other.raw, mic).grant == 0)
        let replacement = try #require(sharing.connect("office", generation: 3))
        sharing.refresh()
        #expect(!input.running && sharing.owner == nil)
        #expect(sheprdr_media_status(replacement.raw, mic).grant == 0)
    }

    @Test func stopWhileTheFirstShareIsBeingConfirmedInvalidatesThatConfirmation() throws {
        let input = TestMicrophone()
        let sharing = MicrophoneSharing(input: input)
        let route = try #require(sharing.connect("office", generation: 1))
        sharing.share(route, label: "Office", device: input.usb) { _ in
            sharing.stop()
            return true
        }
        #expect(input.requests.isEmpty && sharing.state == .off)
        #expect(sheprdr_media_status(route.raw, mic).grant == 0)
    }

    @Test func replacingAGrantDuringConfirmationIgnoresBothOldReplies() throws {
        let input = TestMicrophone()
        let sharing = MicrophoneSharing(input: input)
        let one = try #require(sharing.connect("one", generation: 1))
        let two = try #require(sharing.connect("two", generation: 1))
        try #require(sheprdr_media_guest_open_microphone(one.raw, 44100, 441) != 0)
        sharing.share(one, label: "First", device: input.usb) { _ in true }
        let first = try #require(input.requests.first)
        sharing.share(two, label: "Second", device: input.usb) { _ in
            sharing.share(one, label: "First", device: input.builtIn) { _ in true }
            return true
        }
        try #require(input.requests.count == 2)
        first(true)
        #expect(sharing.owner == "one" && sharing.state == .waiting && input.starts.isEmpty)
        #expect(sheprdr_media_status(two.raw, mic).grant == 0)
        input.requests[1](true)
        #expect(input.starts.count == 1 && input.starts.first?.0 == input.builtIn.id)
        sharing.stop()
    }

    @Test func movesRequireConfirmationAndDeviceLossNeverSelectsAnotherMic() throws {
        let input = TestMicrophone()
        let sharing = MicrophoneSharing(input: input)
        let one = try #require(sharing.connect("one", generation: 1))
        let two = try #require(sharing.connect("two", generation: 2))
        var problems: [MicrophoneProblem] = []
        sharing.onProblem = { problems.append($0) }
        sharing.share(one, label: "First", device: input.usb) { _ in true }
        input.requests[0](true)
        #expect(!input.running && sharing.state == .ready)
        #expect(sheprdr_media_guest_open_microphone(one.raw, 48000, 480) != 0)
        sharing.refresh()
        #expect(input.running && input.starts[0].0 == 8)
        sharing.share(two, label: "Second", device: input.builtIn) { from in
            #expect(from == "First")
            return false
        }
        #expect(sharing.owner == "one" && input.stops == 0 && input.requests.count == 1)
        sharing.share(two, label: "Second", device: input.builtIn) { $0 == "First" }
        #expect(input.stops == 1 && sheprdr_media_status(one.raw, mic).grant == 0)
        #expect(sheprdr_media_guest_open_microphone(two.raw, 44100, 2048) != 0)
        input.requests[1](true)
        #expect(input.running && sharing.owner == "two")
        input.unplugged = true
        sharing.refresh()
        #expect(!input.running && sharing.state == .off && problems == [.device])
        #expect(input.starts.count == 2 && sheprdr_media_status(two.raw, mic).capture == 0)
    }

    @Test func denialCaptureFailureAndRevocationReleaseTheRoute() throws {
        let input = TestMicrophone()
        let sharing = MicrophoneSharing(input: input)
        let session = try #require(sharing.connect("desktop", generation: 1))
        var problems: [MicrophoneProblem] = []
        sharing.onProblem = { problems.append($0) }
        #expect(sheprdr_media_guest_open_microphone(session.raw, 44100, 441) != 0)
        func request(_ allow: Bool) {
            sharing.share(session, label: "Desktop", device: input.builtIn) { _ in true }
            input.requests.last?(allow)
        }
        request(false)
        #expect(!input.running && sharing.state == .off)
        input.fail = true
        request(true)
        #expect(!input.running && sharing.state == .off)
        input.fail = false
        request(true)
        input.authorized = false
        sharing.refresh()
        #expect(!input.running && sharing.state == .off)
        #expect(problems == [.permission, .capture, .permission])
        #expect(sheprdr_media_status(session.raw, mic).grant == 0)
    }
}
#endif
