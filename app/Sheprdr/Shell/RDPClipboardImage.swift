#if canImport(CSheprdrRDP)
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum RDPClipboardError: String, LocalizedError {
    case invalidImage = "The clipboard image is damaged, too large or unsupported."
    var errorDescription: String? { rawValue }
}

struct RDPClipboardImage {
    let png: Data
    let dib: Data
    var tiff: Data? {
        guard let image = try? Self.decode(png, type: .png) else { return nil }
        return try? Self.encode(image, type: .tiff)
    }

    init(png: Data) throws { try self.init(image: Self.decode(png, type: .png)) }
    init(tiff: Data) throws { try self.init(image: Self.decode(tiff, type: .tiff)) }

    init(dib: Data) throws {
        // Restore a BMP file header only after validating the DIB. Strip any V4/V5
        // profile paths and metadata and pass only a plain BI_RGB raster to ImageIO.
        guard dib.count >= 40, dib.count <= Self.maxBytes + 124 else { throw RDPClipboardError.invalidImage }
        let header = try dib.withUnsafeBytes { raw -> Int in
            func u32(_ offset: Int) -> UInt32 {
                UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
            let header = Int(u32(0)), width = Int(u32(4)), height = abs(Int(Int32(bitPattern: u32(8))))
            let bits = Int(u32(12) >> 16)
            guard [40, 108, 124].contains(header), Self.valid(width, height),
                  u32(12) & 0xffff == 1, bits == 24 || bits == 32,
                  u32(16) == 0, u32(32) == 0 else { throw RDPClipboardError.invalidImage }
            let size = ((width * bits + 31) / 32) * 4 * height
            guard dib.count == header + size, u32(20) == 0 || u32(20) == size else {
                throw RDPClipboardError.invalidImage
            }
            return header
        }
        var bmp = Data([0x42, 0x4d])
        bmp.appendLE(54 + dib.count - header)
        bmp.appendLE(0)
        bmp.appendLE(54)
        bmp.appendLE(40)
        bmp.append(dib.dropFirst(4).prefix(36))
        bmp.append(dib.dropFirst(header))
        try self.init(image: Self.decode(bmp, type: .bmp))
    }

    private static let maxBytes = 64 * 1024 * 1024

    private static func valid(_ width: Int, _ height: Int) -> Bool {
        (1...8192).contains(width) && (1...8192).contains(height) && width * height <= maxBytes / 4
    }

    private static func decode(_ bytes: Data, type: UTType) throws -> CGImage {
        guard bytes.count <= maxBytes + (type == .bmp ? 54 : 0),
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              CGImageSourceGetType(source) as String? == type.identifier,
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              valid(width, height), (properties[kCGImagePropertyDepth] as? Int ?? 8) <= 16,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width == width, image.height == height,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { throw RDPClipboardError.invalidImage }
        return image
    }

    private static func encode(_ image: CGImage, type: UTType) throws -> Data {
        let bytes = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(bytes, type.identifier as CFString, 1, nil) else {
            throw RDPClipboardError.invalidImage
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination), bytes.length <= maxBytes else { throw RDPClipboardError.invalidImage }
        return bytes as Data
    }

    private init(image: CGImage) throws {
        png = try Self.encode(image, type: .png)
        let width = image.width, height = image.height, stride = width * 4
        var data = Data()
        for word in [40, width, height, (32 << 16) | 1, 0, stride * height, 0, 0, 0, 0] {
            data.appendLE(word)
        }
        // CF_DIB is bottom-up BGRX. Flatten transparency over white for non-PNG guests.
        data.append(Data(repeating: 255, count: stride * height))
        try data.withUnsafeMutableBytes { raw in
            let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
            guard let base = raw.baseAddress, let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: base + 40, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: stride, space: space, bitmapInfo: info) else {
                throw RDPClipboardError.invalidImage
            }
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        dib = data
    }
}

private extension Data {
    mutating func appendLE(_ number: Int) {
        Swift.withUnsafeBytes(of: UInt32(number).littleEndian) { append(contentsOf: $0) }
    }
}
#endif
