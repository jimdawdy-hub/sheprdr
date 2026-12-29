#if canImport(CSheprdrRDP)
import CSheprdrRDP
import Foundation
import Testing
@testable import SheprdrCompanion

struct CameraPictureTests {
    private let parameters = [Data([0x67, 4]), Data([0x68, 5])]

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
