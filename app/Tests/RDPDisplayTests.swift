#if canImport(CSheprdrRDP)
import CoreGraphics
import CSheprdrRDP
import Foundation
import Testing
@testable import SheprdrCompanion

@Test func rdpDisplayReadsFullSizeFramesWithoutConsumingPresentationOrCrossingGenerations() throws {
    let store = try #require(sheprdr_frame_store_create())
    defer { sheprdr_frame_store_destroy(store) }
    func paint(_ generation: UInt64, _ width: Int, _ height: Int, _ color: UInt8) throws {
        let pixels = [UInt8](repeating: color, count: width * height * 4)
        var rect = SheprdrRect(x: 0, y: 0, width: width, height: height)
        let start = DispatchTime.now().uptimeNanoseconds
        let painted = pixels.withUnsafeBufferPointer {
            sheprdr_frame_store_update(store, generation, $0.baseAddress, $0.count, width * 4, &rect, 1)
        }
        try #require(painted)
        let stamp = sheprdr_frame_store_activity(store, generation).damage_time_ns
        #expect((start...DispatchTime.now().uptimeNanoseconds).contains(stamp))
    }
    func snapshot(_ revision: UInt64) -> OpaquePointer? { sheprdr_frame_store_snapshot(store, revision) }
    var display = RDPDisplay(generation: 20)
    try #require(sheprdr_frame_store_begin(store, 20, 640, 480))
    try paint(20, 640, 480, 12)
    let firstCapture = display.image(presenting: false, from: snapshot)
    let original = try #require(firstCapture)
    #expect(original.width == 640 && original.height == 480)
    #expect(display.revision == 0)
    try #require(display.image(presenting: true, from: snapshot) != nil)
    let revision = display.revision
    #expect(display.image(presenting: true, from: snapshot) == nil)
    #expect(display.image(presenting: false, from: snapshot) != nil)

    try #require(sheprdr_frame_store_resize(store, 20, 1200, 720))
    #expect(display.image(presenting: true, from: snapshot) == nil)
    try paint(20, 1200, 720, 48)
    let secondCapture = display.image(presenting: false, from: snapshot)
    let resized = try #require(secondCapture)
    #expect(resized.width == 1200 && resized.height == 720 && resized.bytesPerRow == 4800)
    #expect(display.revision == revision)
    try #require(display.image(presenting: true, from: snapshot) != nil)
    #expect(display.revision > revision)

    let lastPresented = display.revision
    try #require(sheprdr_frame_store_begin(store, 21, 640, 480))
    try paint(21, 640, 480, 99)
    #expect(display.image(presenting: false, from: snapshot) == nil)
    #expect(display.image(presenting: true, from: snapshot) == nil)
    #expect(display.revision == lastPresented)
    let originalData = try #require(original.dataProvider?.data)
    let resizedData = try #require(resized.dataProvider?.data)
    #expect(CFDataGetBytePtr(originalData)?[0] == 12)
    #expect(CFDataGetBytePtr(resizedData)?[0] == 48)
}

@Test func rdpDisplayScopesResizeToItsOwnGenerationAndHonorsFixedResolution() {
    var requests: [(UInt64, UInt32, UInt32)] = []
    func send(_ generation: UInt64, _ width: UInt32, _ height: UInt32) {
        requests.append((generation, width, height))
    }
    let fixed = RDPDisplay(generation: 12, dynamicResolution: false)
    fixed.requestResize(width: 1280, height: 720, send: send)
    let dynamic = RDPDisplay(generation: 13)
    dynamic.requestResize(width: -1, height: 720, send: send)
    dynamic.requestResize(width: 1280, height: .max, send: send)
    dynamic.requestResize(width: 1280, height: 720, send: send)
    #expect(requests.count == 1)
    if let request = requests.first { #expect(request == (13, 1280, 720)) }
}
#endif
