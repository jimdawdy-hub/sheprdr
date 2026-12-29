#if canImport(CSheprdrRDP)
import CSheprdrRDP
import Foundation

struct CameraPicture {
    let bytes: Data
    let keyframe: Bool

    init?(avcc: Data, lengthSize: Int, parameterSets: [Data]) {
        let limit = Int(SHEPRDR_MEDIA_MAX_VIDEO_BYTES)
        guard [1, 2, 4].contains(lengthSize), avcc.count <= limit else { return nil }
        let startCode = Data([0, 0, 0, 1])
        var picture = Data(capacity: avcc.count)
        var remaining = avcc
        var idr: Bool?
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
                idr = independent
            case 6...13: break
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
            picture.insert(contentsOf: prefix, at: 0)
        }
        self.bytes = picture
        self.keyframe = idr
    }
}
#endif
