#if canImport(CSheprdrRDP)
import CSheprdrRDP
import Foundation
import Testing
@testable import SheprdrCompanion

struct CameraPictureTests {
    private let parameters = [Data([0x67, 4]), Data([0x68, 5])]
    private static let intelSPS = [
        Data([0x27, 0x42, 0x00, 0x1e, 0x89, 0x8b, 0x60, 0x50, 0x17, 0xfc,
              0xb8, 0x08, 0x60, 0x60, 0x00, 0xbb, 0x80, 0x00, 0x2e, 0xe0,
              0xbd, 0xef, 0x83, 0xe1, 0x10, 0x8d, 0xc0]),
        Data([0x27, 0x42, 0x00, 0x1f, 0x89, 0x8b, 0x60, 0x28, 0x02, 0xdd,
              0x80, 0x86, 0x06, 0x00, 0x0b, 0xb8, 0x00, 0x02, 0xee, 0x0b,
              0xde, 0xf8, 0x3e, 0x11, 0x08, 0xdc]),
        Data([0x27, 0x42, 0x00, 0x28, 0x89, 0x8b, 0x60, 0x3c, 0x01, 0x13,
              0xf2, 0xe0, 0x21, 0x81, 0x80, 0x02, 0xee, 0x00, 0x00, 0xbb,
              0x82, 0xf7, 0xbe, 0x0f, 0x84, 0x42, 0x37])
    ]
    private let intelPPS = Data([0x28, 0xce, 0x1f, 0x20])
    private let idr = Data([0x25, 0xb8, 0, 0x40, 0, 4, 0x7f, 0xff, 0xfc, 0x3c, 0x34, 0x50])

    private func checkPacking(_ sets: [Data], _ units: [Data], constrained: Bool = false, keyframe: Bool = true) throws {
        var avcc = Data([99])
        for unit in units {
            avcc.append(contentsOf: [0, 0, 0, UInt8(unit.count)])
            avcc.append(unit)
        }
        let picture = try #require(CameraPicture(avcc: avcc.dropFirst(), lengthSize: 4, parameterSets: sets))
        var expected = Data()
        for unit in (keyframe ? sets : []) + units {
            expected.append(contentsOf: [0, 0, 0, 1])
            expected.append(unit)
        }
        if constrained { expected[6] = 0xc0 }
        #expect(picture.keyframe == keyframe)
        #expect(picture.bytes == expected)
    }

    @Test(arguments: CameraPictureTests.intelSPS)
    func intelKeyframeChangesOnlyTheBaselineConstraintByte(sps: Data) throws {
        let sets = [(Data([99]) + sps).dropFirst(), (Data([99]) + intelPPS).dropFirst()]
        try checkPacking(sets, [idr], constrained: true)
        let sei = Data([6, 3, 1, 0xff, 0x80])
        let next = Data([0x25, 0xb8, 0, 0x20, 0, 1, 0x7f, 0xff, 0xff, 0x0f, 0x0d, 0x14])
        try checkPacking(sets, [sei, next], constrained: true)
    }

    @Test func otherParameterSetsStayByteExact() throws {
        let sps = Self.intelSPS[1]
        let fullRange = Data([0x27, 0x42, 0x00, 0x1f, 0x89, 0x8b, 0x60, 0x28, 0x02, 0xdd,
                              0x80, 0xb6, 0x30, 0x30, 0x00, 0x5d, 0xc0, 0x00, 0x17, 0x70,
                              0x5e, 0xf7, 0xc1, 0xf0, 0x88, 0x46, 0xe0])
        for other in [fullRange, sps.dropLast(), sps + Data([0]), Data([0x27, 0x4d]) + sps.dropFirst(2),
                      Data([0x27, 0x42, 0x40]) + sps.dropFirst(3),
                      Data([0x27, 0x42, 0xc0]) + sps.dropFirst(3)] {
            try checkPacking([other, intelPPS], [idr])
        }
        for other in [intelPPS.dropLast(), Data([0x28, 0xc6, 0x1f, 0x20]), // more slice groups
                      Data([0x28, 0xce, 0x1f, 0x60])] { // redundant picture count
            try checkPacking([sps, other], [idr])
        }
        try checkPacking([intelPPS, sps], [idr])
        try checkPacking([sps, intelPPS, sps], [idr])
    }

    @Test func otherSlicesAndInlineParameterSetsStayByteExact() throws {
        let sps = Self.intelSPS[1]
        let sets = [sps, intelPPS]
        for units in [[idr, idr], [sps, idr], [intelPPS, idr], [idr, sps],
                      [idr.prefix(2)], [idr.prefix(4)],
                      [Data([0x25, 0x4e]) + idr.dropFirst(2)], // first macroblock 1
                      [Data([0x25, 0xb4]) + idr.dropFirst(2)], // picture parameter set 1
                      [Data([0x25, 0xb8, 0, 0xc0]) + idr.dropFirst(4)]] { // nonzero frame number
            try checkPacking(sets, units)
        }
        try checkPacking(sets, [Data([0x21]) + idr.dropFirst()], keyframe: false)
    }

    @Test func keyframeIncludesParameterSetsOnceBeforeMetadataAndSlices() throws {
        let avcc = Data([99, 0,0,0,2, 6,1, 0,0,0,2, 0x65,2, 0,0,0,2, 0x65,3]).dropFirst()
        let picture = try #require(CameraPicture(avcc: avcc, lengthSize: 4, parameterSets: parameters))
        #expect(picture.keyframe)
        #expect(picture.bytes == Data([0,0,0,1, 0x67,4, 0,0,0,1, 0x68,5,
                                       0,0,0,1, 6,1, 0,0,0,1, 0x65,2, 0,0,0,1, 0x65,3]))
    }

    @Test(arguments: [1, 2, 4])
    func deltaSkipsParameterSets(lengthSize: Int) throws {
        let prefix = Data(repeating: 0, count: lengthSize - 1)
        let avcc = prefix + Data([2, 0x41, 9])
        let picture = try #require(CameraPicture(avcc: avcc, lengthSize: lengthSize, parameterSets: parameters))
        #expect(!picture.keyframe)
        #expect(picture.bytes == Data([0,0,0,1, 0x41,9]))
    }

    @Test func refusesMissingOrMalformedConfigurationOnIDR() {
        let avcc = Data([2, 0x65, 3])
        for sets in [[], [parameters[0]], [parameters[1]], [Data(), parameters[1]], [parameters[0], avcc]] {
            #expect(CameraPicture(avcc: avcc, lengthSize: 1, parameterSets: sets) == nil)
        }
    }

    @Test func rejectsIncompleteAndInvalidPictures() {
        for size in [-1, 0, 3, 5] {
            #expect(CameraPicture(avcc: Data([0,0,2, 0x41,1]), lengthSize: size, parameterSets: []) == nil)
        }
        for avcc in [Data(), Data([0]), Data([0,0]), Data([0,2, 0x41]), Data([0,2, 0x41,1, 0]),
                     Data([0,2, 0xc1,1]), Data([0,2, 6,1]), Data([0,2, 0x41,1, 0,2, 0x65,1])] {
            #expect(CameraPicture(avcc: avcc, lengthSize: 2, parameterSets: parameters) == nil)
        }
        #expect(CameraPicture(avcc: Data([255,255,255,255]), lengthSize: 4, parameterSets: []) == nil)
    }

    @Test func countsHeadersAgainstTheTransportLimit() {
        let limit = Int(SHEPRDR_MEDIA_MAX_VIDEO_BYTES)
        let length = UInt32(limit - 4).bigEndian
        var avcc = withUnsafeBytes(of: length) { Data($0) }
        avcc.append(0x41)
        avcc.append(Data(repeating: 1, count: limit - 5))
        #expect(CameraPicture(avcc: avcc, lengthSize: 4, parameterSets: [])?.bytes.count == limit)
        avcc[4] = 0x65
        #expect(CameraPicture(avcc: avcc, lengthSize: 4, parameterSets: parameters) == nil)
        avcc.append(0)
        #expect(CameraPicture(avcc: avcc, lengthSize: 4, parameterSets: []) == nil)
    }
}
#endif
