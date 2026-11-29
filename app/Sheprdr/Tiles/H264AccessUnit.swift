import Foundation

struct H264AccessUnit {
    enum Invalid: Error { case byteStream, oversized, missingPicture }
    static let maxBytes = 8 * 1024 * 1024

    let sps: Data?
    let pps: Data?
    let isKeyFrame: Bool
    let video: Data

    init(annexB: Data) throws {
        guard annexB.count <= Self.maxBytes else { throw Invalid.oversized }
        self = try annexB.withUnsafeBytes { bytes in
            guard let first = Self.startCode(in: bytes, from: 0), first.start == 0 else { throw Invalid.byteStream }
            var marker = first
            var sps: Data?
            var pps: Data?
            var sawPicture = false
            var isKeyFrame = false
            var video = Data()

            while true {
                let next = Self.startCode(in: bytes, from: marker.payload)
                var end = next?.start ?? bytes.count
                while end > marker.payload, bytes[end - 1] == 0 { end -= 1 }
                guard end > marker.payload, bytes[marker.payload] & 0x80 == 0 else { throw Invalid.byteStream }
                let type = bytes[marker.payload] & 0x1f
                let nal = bytes[marker.payload..<end]
                switch type {
                case 7:
                    sps = Data(nal)
                case 8:
                    pps = Data(nal)
                default:
                    sawPicture = sawPicture || (1...5).contains(type)
                    isKeyFrame = isKeyFrame || type == 5
                    var length = UInt32(nal.count).bigEndian
                    withUnsafeBytes(of: &length) { video.append(contentsOf: $0) }
                    video.append(contentsOf: nal)
                }
                guard let next else { break }
                marker = next
            }
            guard sawPicture else { throw Invalid.missingPicture }
            return H264AccessUnit(sps: sps, pps: pps, isKeyFrame: isKeyFrame, video: video)
        }
    }

    private init(sps: Data?, pps: Data?, isKeyFrame: Bool, video: Data) {
        self.sps = sps
        self.pps = pps
        self.isKeyFrame = isKeyFrame
        self.video = video
    }

    private static func startCode(in bytes: UnsafeRawBufferPointer, from index: Int) -> (start: Int, payload: Int)? {
        var firstZero: Int?
        for cursor in index..<bytes.count {
            switch bytes[cursor] {
            case 0:
                if firstZero == nil { firstZero = cursor }
            case 1:
                if let start = firstZero, cursor - start >= 2 { return (start, cursor + 1) }
                firstZero = nil
            default:
                firstZero = nil
            }
        }
        return nil
    }
}
