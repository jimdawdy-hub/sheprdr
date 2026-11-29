import Foundation

struct RDPDrawStatistics: Encodable {
    private(set) var latestRevision: UInt64 = 0
    private(set) var drawn: UInt64 = 0
    private(set) var coalesced: UInt64 = 0

    mutating func recordDraw(revision: UInt64) {
        guard revision > latestRevision else { return }
        coalesced += revision - latestRevision - 1
        drawn += 1
        latestRevision = revision
    }
}

struct MoonlightInputStatistics: Encodable {
    private(set) var submitted: UInt64 = 0
    private(set) var missingBeforeRenderer: UInt64 = 0
    private var latestSequence: UInt32?

    private enum CodingKeys: String, CodingKey { case submitted, missingBeforeRenderer }

    mutating func recordSubmission(sequence: UInt32) {
        submitted += 1
        if let latestSequence {
            let distance = sequence &- latestSequence
            guard distance > 0, distance < 0x8000_0000 else { return }
            missingBeforeRenderer += UInt64(distance - 1)
        }
        latestSequence = sequence
    }
}

struct MoonlightRenderStatistics: Encodable {
    let frames: Int
    let dropped: Int
}

struct NativeFrameSample: Encodable {
    let event = "native_frame_stats"
    let timestamp = Date().timeIntervalSince1970
    let uptime = ProcessInfo.processInfo.systemUptime
    let tile: String
    let generation: UInt64
    let width: Int
    let height: Int
    var rdp: RDPDrawStatistics? = nil
    var moonlight: MoonlightInputStatistics? = nil
    var rendererEpoch: UInt64? = nil
    var renderer: MoonlightRenderStatistics? = nil
}
