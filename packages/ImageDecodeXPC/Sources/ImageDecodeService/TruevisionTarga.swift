import Foundation
import ImageDecodeCore
import ImageDecodeTransport
import PlatformServices

struct TruevisionTarga {
    static let type = "com.truevision.tga-image"
    let width: Int
    let height: Int
    let hasAlpha: Bool
    private let data: Data
    private let pixelBytes: Int
    private let encodedPixels: Range<Int>
    private let runLengthEncoded: Bool
    private let topOrigin: Bool
    private let rightOrigin: Bool

    init?(_ data: Data, isCancelled: () -> Bool) {
        let header = Array(data.prefix(18))
        guard header.count == 18, header[1] == 0, header[2] == 2 || header[2] == 10,
              header[3 ... 7].allSatisfy({ $0 == 0 }), header[17] & 0xc0 == 0 else { return nil }
        func word(_ index: Int) -> Int { Int(header[index]) | Int(header[index + 1]) << 8 }
        width = word(12)
        height = word(14)
        guard ImageDecodeLimits.validSource(width: width, height: height),
              width * height <= ImageDecodeLimits.maximumOutputBytes / 4 else { return nil }
        let bits = header[16], attributes = header[17] & 0x0f
        guard bits == 24 && attributes == 0 || bits == 32 && (attributes == 0 || attributes == 8) else { return nil }
        pixelBytes = Int(bits / 8)
        hasAlpha = attributes == 8
        topOrigin = header[17] & 0x20 != 0
        rightOrigin = header[17] & 0x10 != 0
        runLengthEncoded = header[2] == 10
        let first = data.startIndex + 18 + Int(header[0])
        var end = data.endIndex
        if data.count >= 44, data.suffix(18).elementsEqual("TRUEVISION-XFILE.\0".utf8) {
            end -= 26
            guard data[end ..< end + 8].allSatisfy({ $0 == 0 }) else { return nil }
        }
        guard first <= end else { return nil }
        encodedPixels = first ..< end
        self.data = data
        guard !isCancelled(), visitPixels(isCancelled: isCancelled, visit: { _, _, _, _ in }) else { return nil }
    }

    private func visitPixels(isCancelled: () -> Bool, visit: (Int, Int, Int, Bool) -> Void) -> Bool {
        let count = width * height
        var position = encodedPixels.lowerBound
        var written = 0
        while written < count {
            if isCancelled() { return false }
            let run: Int, repeated: Bool
            if runLengthEncoded {
                guard position < encodedPixels.upperBound else { return false }
                let packet = Int(data[position])
                position += 1
                run = (packet & 0x7f) + 1
                repeated = packet & 0x80 != 0
            } else {
                run = min(4096, count - written)
                repeated = false
            }
            guard run <= count - written else { return false }
            let bytes = (repeated ? 1 : run) * pixelBytes
            guard bytes <= encodedPixels.upperBound - position else { return false }
            visit(written, run, position, repeated)
            position += bytes
            written += run
        }
        return position == encodedPixels.upperBound
    }

    func decode(maximum requested: Int, workingSet: ImageDecodeWorkingSet, isCancelled: () -> Bool) throws -> PlatformImage? {
        guard !isCancelled(),
              let maximum = ImageDecodeLimits.thumbnailMaximum(width: width, height: height, requested: requested) else { return nil }
        let side = max(width, height)
        let outputWidth = max(1, width * maximum / side), outputHeight = max(1, height * maximum / side)
        guard ImageDecodeLimits.validOutput(width: outputWidth, height: outputHeight) else { return nil }
        try workingSet.reserve(width * height * 16 + outputWidth * outputHeight * 12 + (width + outputWidth + outputHeight) * 16)
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        guard visitPixels(isCancelled: isCancelled, visit: { first, run, position, repeated in
            for index in 0 ..< run {
                let source = position + (repeated ? 0 : index * pixelBytes)
                let ordinal = first + index
                let column = ordinal % width, row = ordinal / width
                let x = rightOrigin ? width - 1 - column : column
                let y = topOrigin ? row : height - 1 - row
                let target = (y * width + x) * 4
                let alpha = hasAlpha ? Int(data[source + 3]) : 255
                rgba[target] = UInt8((Int(data[source + 2]) * alpha + 127) / 255)
                rgba[target + 1] = UInt8((Int(data[source + 1]) * alpha + 127) / 255)
                rgba[target + 2] = UInt8((Int(data[source]) * alpha + 127) / 255)
                rgba[target + 3] = UInt8(alpha)
            }
        }), !isCancelled() else { return nil }
        return PlatformImage(width: width, height: height, pixels: PlatformPixels(premultipliedRGBA: Data(rgba)))?.resized(width: outputWidth, height: outputHeight)
    }
}
