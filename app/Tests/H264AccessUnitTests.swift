import Foundation
import Testing
@testable import SheprdrCompanion

@Test func h264ConvertsMixedAnnexBPrefixesAndSeparatesParameterSets() throws {
    let annexB = Data([
        0, 0, 0, 1, 0x67, 0x64, 0x00, 0x28,
        0, 0, 1, 0x68, 0x49, 0x80,
        0, 0, 1, 0x06, 0x85,
        0, 0, 0, 1, 0x65, 0x88, 0x84,
    ])
    let unit = try H264AccessUnit(annexB: annexB)
    #expect(unit.sps == Data([0x67, 0x64, 0x00, 0x28]))
    #expect(unit.pps == Data([0x68, 0x49, 0x80]))
    #expect(unit.isKeyFrame)
    #expect(unit.video == Data([0, 0, 0, 2, 0x06, 0x85, 0, 0, 0, 3, 0x65, 0x88, 0x84]))
}

@Test func h264AcceptsInterFramesAndPreservesEmulationPreventionBytes() throws {
    let unit = try H264AccessUnit(annexB: Data([0, 0, 1, 0x41, 2, 0, 0, 3, 1, 0x80]))
    #expect(!unit.isKeyFrame)
    #expect(unit.sps == nil)
    #expect(unit.pps == nil)
    #expect(unit.video == Data([0, 0, 0, 7, 0x41, 2, 0, 0, 3, 1, 0x80]))
}

@Test(arguments: [
    Data([0x41, 0x77]),
    Data([0, 0, 1, 0, 0, 1, 0x41, 0x80]),
    Data([0, 0, 1, 0x67, 0x64, 0, 0, 1, 0x68, 0x80]),
    Data([7, 0, 0, 1, 0x41, 0x80]),
])
func h264RejectsMissingPicturesOrInvalidAnnexB(_ bytes: Data) {
    #expect(throws: (any Error).self) { _ = try H264AccessUnit(annexB: bytes) }
}
