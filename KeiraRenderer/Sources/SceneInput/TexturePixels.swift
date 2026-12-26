// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation

extension SceneTexture {
    static func sampleBlocks(_ bytes: Data, format: Int, width: Int, height: Int, step: Int) throws -> Data {
        let encoding: BlockEncoding = format == 7 ? .bc1 : (format == 6 ? .bc2 : .bc3)
        return try encoding.expand(bytes, width: width, height: height, step: step)
    }

    static func texturePixels(_ pixels: Data, format: Int, width: Int, height: Int) throws -> CGImage {
        let samples: Data
        let channels: Int
        switch format {
        case 0, 8, 9:
            channels = format == 0 ? 4 : (format == 8 ? 2 : 1)
            guard pixels.count == width * height * channels else {
                throw SceneInputError.malformed("texture pixels")
            }
            samples = pixels
        case 4, 6, 7:
            channels = 4
            let encoding: BlockEncoding = format == 7 ? .bc1 : (format == 6 ? .bc2 : .bc3)
            samples = try encoding.expand(pixels, width: width, height: height)
        default:
            throw SceneInputError.unsupported("texture pixel format \(format)")
        }
        let alpha: CGImageAlphaInfo = channels == 1 ? .none : .last
        let space = channels == 4 ? CGColorSpaceCreateDeviceRGB() : CGColorSpaceCreateDeviceGray()
        guard let provider = CGDataProvider(data: samples as CFData),
              let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: channels * 8,
                bytesPerRow: width * channels, space: space,
                bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue), provider: provider, decode: nil,
                shouldInterpolate: true, intent: .defaultIntent
              ) else { throw SceneInputError.malformed("texture bitmap") }
        return image
    }
}

// Direct3D block formats. Each block is four rows of four RGB palette indices
// with either one-bit transparency, explicit alpha, or interpolated alpha.
// https://learn.microsoft.com/windows/win32/direct3d11/texture-block-compression-in-direct3d-11
private enum BlockEncoding {
    case bc1, bc2, bc3

    func expand(_ bytes: Data, width: Int, height: Int, step: Int = 1) throws -> Data {
        let stride = self == .bc1 ? 8 : 16
        let columns = (width + 3) / 4, rows = (height + 3) / 4
        guard bytes.count == columns * rows * stride else {
            throw SceneInputError.malformed("compressed texture blocks")
        }
        let outputWidth = width / step
        var result = Data(count: outputWidth * (height / step) * 4)
        result.withUnsafeMutableBytes { target in
            bytes.withUnsafeBytes { source in
                for row in 0..<rows {
                    for column in 0..<columns {
                        let start = (row * columns + column) * stride
                        let color = source.loadUnaligned(fromByteOffset: start + stride - 8, as: UInt64.self)
                        let alpha = self == .bc1 ? 0 : source.loadUnaligned(fromByteOffset: start, as: UInt64.self)
                        let colors = palette(UInt64(littleEndian: color))
                        let indices = UInt64(littleEndian: color) >> 32
                        let opacity = UInt64(littleEndian: alpha)
                        for y in Swift.stride(from: step / 2, to: min(4, height - row * 4), by: step) {
                            for x in Swift.stride(from: step / 2, to: min(4, width - column * 4), by: step) {
                                let i = y * 4 + x
                                var pixel = colors[Int((indices >> (i * 2)) & 3)]
                                if self != .bc1 {
                                    pixel |= alphaValue(opacity, index: i) << 24
                                }
                                let offset = ((row * 4 + y) / step * outputWidth + (column * 4 + x) / step) * 4
                                target.storeBytes(of: pixel.littleEndian, toByteOffset: offset, as: UInt32.self)
                            }
                        }
                    }
                }
            }
        }
        return result
    }

    private func palette(_ block: UInt64) -> SIMD4<UInt32> {
        let a = UInt32(block & 65535), b = UInt32((block >> 16) & 65535)
        let transparent = self == .bc1 && a <= b
        let opaque: UInt32 = self == .bc1 ? 0xff00_0000 : 0
        var entries = SIMD4(opaque, opaque, opaque, transparent ? 0 : opaque)
        // Expand each RGB565 component before interpolating in 8-bit space.
        for channel in 0..<3 {
            let shift = channel == 0 ? 11 : (channel == 1 ? 5 : 0)
            let maximum: UInt32 = channel == 1 ? 63 : 31
            let left = (((a >> shift) & maximum) * 255 + maximum / 2) / maximum
            let right = (((b >> shift) & maximum) * 255 + maximum / 2) / maximum
            let mid1 = transparent ? (left + right) / 2 : (left * 2 + right) / 3
            let mid2 = transparent ? 0 : (left + right * 2) / 3
            entries |= SIMD4(left, right, mid1, mid2) &<< UInt32(8 * channel)
        }
        return entries
    }

    private func alphaValue(_ bits: UInt64, index: Int) -> UInt32 {
        if self == .bc2 { return UInt32((bits >> (index * 4)) & 15) * 17 }
        let code = UInt32((bits >> (16 + index * 3)) & 7)
        let first = UInt32(bits & 255), second = UInt32((bits >> 8) & 255)
        if code == 0 { return first }
        if code == 1 { return second }
        if first <= second, code >= 6 { return code == 6 ? 0 : 255 }
        let steps: UInt32 = first > second ? 7 : 5
        let weight = code - 1
        return (first * (steps - weight) + second * weight) / steps
    }
}

extension SceneTexture {
    /// The system raw LZ4 decoder requires a full destination buffer. For
    /// large RGBA atlases keep only the format's 16-bit match history and a
    /// whole number of scan-line groups. No full-size bitmap is allocated.
    /// https://github.com/lz4/lz4/blob/dev/doc/lz4_Block_format.md
    static func sampleLZ4RGBA(_ bytes: Data, width: Int, height: Int, step: Int) throws -> Data {
        let invalid = SceneInputError.malformed("streamed atlas")
        guard [2, 4].contains(step), (1...16384).contains(width), (1...16384).contains(height),
              width % step == 0, height % step == 0,
              width * height * 4 / (step * step) <= SceneArchive.resourceLimit else { throw invalid }
        let row = width * 4
        let history = 65536
        let band = row * step
        let capacity = ((history + band - 1) / band) * band
        let expected = row * height
        var scratch = Data(count: history + capacity)
        var result = Data(count: expected / (step * step))
        try bytes.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
            try result.withUnsafeMutableBytes { output in
                try scratch.withUnsafeMutableBytes { window in
                    guard let src = input.baseAddress, let dst = output.baseAddress,
                          let buffer = window.baseAddress else { throw invalid }
                    var read = 0, filled = 0, produced = 0, written = 0
                    let line = buffer.advanced(by: history)
                    func flush() throws {
                        guard filled % band == 0 else { throw invalid }
                        for y in stride(from: step / 2, to: filled / row, by: step) {
                            for x in stride(from: step / 2, to: width, by: step) {
                                let rgba = line.loadUnaligned(fromByteOffset: y * row + x * 4, as: UInt32.self)
                                dst.storeBytes(of: rgba, toByteOffset: written, as: UInt32.self)
                                written += 4
                            }
                        }
                        if filled == capacity {
                            buffer.copyMemory(from: buffer.advanced(by: capacity), byteCount: history)
                        }
                        filled = 0
                    }
                    func length(_ nibble: Int) throws -> Int {
                        if nibble < 15 { return nibble }
                        var n = 15
                        while read < input.count {
                            let part = Int(input[read])
                            read += 1
                            n += part
                            if part < 255 { return n }
                        }
                        throw invalid
                    }
                    while read < input.count {
                        let token = Int(input[read])
                        read += 1
                        let literalCount = try length(token >> 4)
                        guard literalCount <= input.count - read, literalCount <= expected - produced else {
                            throw invalid
                        }
                        var literals = literalCount
                        while literals > 0 {
                            let count = min(literals, capacity - filled)
                            line.advanced(by: filled).copyMemory(from: src.advanced(by: read), byteCount: count)
                            filled += count
                            produced += count
                            read += count
                            literals -= count
                            if filled == capacity { try flush() }
                        }
                        if read == input.count {
                            guard produced == expected, literalCount >= min(5, expected) else { throw invalid }
                            try flush()
                            return
                        }
                        guard read + 2 <= input.count, expected - produced >= 12 else { throw invalid }
                        let offset = Int(input[read]) | Int(input[read + 1]) << 8
                        read += 2
                        var remaining = try length(token & 15) + 4
                        guard offset > 0, offset <= produced, remaining <= expected - produced else { throw invalid }
                        while remaining > 0 {
                            let count = min(remaining, capacity - filled)
                            let target = line.advanced(by: filled)
                            var copied = min(offset, count)
                            target.copyMemory(from: target.advanced(by: -offset), byteCount: copied)
                            // Overlapping matches repeat the same prefix.
                            // Grow it using disjoint source/destination spans.
                            while copied < count {
                                let n = min(copied, count - copied)
                                target.advanced(by: copied).copyMemory(from: target, byteCount: n)
                                copied += n
                            }
                            filled += count
                            produced += count
                            remaining -= count
                            if filled == capacity { try flush() }
                        }
                    }
                    throw invalid
                }
            }
        }
        return result
    }
}
