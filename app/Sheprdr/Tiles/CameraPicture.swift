#if canImport(CSheprdrRDP)
import CSheprdrRDP
import Foundation

struct CameraPicture {
    let bytes: Data
    let keyframe: Bool

    // Windows DXVA requires constraint_set1_flag for Baseline. Limit the label
    // to the Intel VideoToolbox headers verified at 360p, 720p and 1080p.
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
    // PPS 0 uses SPS 0, one slice group and no redundant slices.
    private static let intelPPS = Data([0x28, 0xce, 0x1f, 0x20])

    init?(avcc: Data, lengthSize: Int, parameterSets: [Data]) {
        let limit = Int(SHEPRDR_MEDIA_MAX_VIDEO_BYTES)
        guard [1, 2, 4].contains(lengthSize), avcc.count <= limit else { return nil }
        let startCode = Data([0, 0, 0, 1])
        var picture = Data(capacity: avcc.count)
        var remaining = avcc
        var idr: Bool?
        var singleIntelSlice = true
        while !remaining.isEmpty {
            guard remaining.count >= lengthSize else { return nil }
            let length = remaining.prefix(lengthSize).reduce(0) { ($0 << 8) | Int($1) }
            remaining = remaining.dropFirst(lengthSize)
            guard length > 1, length <= remaining.count, length <= limit - picture.count - 4,
                  let header = remaining.first, header & 0x80 == 0 else { return nil }
            switch header & 0x1f {
            case 1, 5:
                let independent = header & 0x1f == 5
                if let idr, idr != independent { return nil }
                if independent {
                    // The first 25 bits encode an IDR at macroblock 0, I slice
                    // type 2, PPS 0 and a zero 12-bit frame number.
                    singleIntelSlice = singleIntelSlice && idr == nil && length >= 7 &&
                        remaining.starts(with: [0x25, 0xb8, 0]) && remaining[remaining.startIndex + 3] & 0x80 == 0
                }
                idr = independent
            case 6...13:
                if header != 6 { singleIntelSlice = false }
            default: return nil
            }
            picture.append(startCode)
            picture.append(remaining.prefix(length))
            remaining = remaining.dropFirst(length)
        }
        guard let idr else { return nil }
        if idr {
            var prefix = Data()
            var hasSPS = false
            var hasPPS = false
            for set in parameterSets {
                guard set.count > 1, set.count <= limit - picture.count - prefix.count - 4,
                      let header = set.first, header & 0x80 == 0 else { return nil }
                switch header & 0x1f {
                case 7: hasSPS = true
                case 8: hasPPS = true
                case 13: break
                default: return nil
                }
                prefix.append(startCode)
                prefix.append(set)
            }
            guard hasSPS && hasPPS else { return nil }
            if singleIntelSlice, parameterSets.count == 2, Self.intelSPS.contains(parameterSets[0]),
               parameterSets[1] == Self.intelPPS {
                prefix[startCode.count + 2] = 0xc0 // Signal Constrained Baseline in the inserted SPS.
            }
            picture.insert(contentsOf: prefix, at: 0)
        }
        self.bytes = picture
        self.keyframe = idr
    }
}
#endif
