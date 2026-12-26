// SPDX-License-Identifier: MIT

import Compression
import CoreGraphics
import Foundation
import ImageIO

enum SceneTexture {
    static func estimatedBytes(_ header: Data, encoded: Int, movies: inout Int) throws -> Int {
        var input = BinaryInput(header)
        guard try input.text(length: 18) == "TEXV0005\0TEXI0001\0" else { return 0 }
        let format = try input.integer(), flags = try input.integer()
        guard flags & 64 == 0 else { return 0 }
        var movie = flags & 32 != 0
        _ = try input.take(20)
        let tag = try input.text(length: 9)
        let pages = try input.integer()
        guard (1...16).contains(pages) else { return 0 }
        switch tag {
        case "TEXB0001\0", "TEXB0002\0": break
        case "TEXB0003\0": _ = try input.integer()
        case "TEXB0004\0":
            _ = try input.integer()
            let video = try input.integer()
            movie = movie || video == 1
        default: return 0
        }
        _ = try input.integer()
        let width = try input.integer(), height = try input.integer()
        try checkStorage(width, height)
        if movie {
            let bytes = encoded > SceneArchive.resourceLimit ? SceneMovieSlice.reservation : encoded
            movies += bytes + width * height * 16
            return 0
        }
        return pages * width * height * (format == 9 ? 1 : (format == 8 ? 2 : 4))
    }

    static func decode(_ bytes: Data, budget: Int, preferredDivisor: Int = 1,
                       maximumDimension: Int = 16_384, additionalMipLimit: Int = 0) throws -> SceneVisual {
        if isRaster(bytes) {
            let frames = try raster(bytes, budget: budget)
            return try .texture(limited(frames, to: maximumDimension))
        }
        if LocalMovie.hasSignature(bytes) { return try .video(LocalMovie.validated(bytes)) }
        // Container field layout described by the independent MIT format notes
        // https://github.com/shlTou/we-tex-extract/blob/main/docs/FORMAT.md
        var input = BinaryInput(bytes)
        guard try input.text(length: 9) == "TEXV0005\0",
              try input.text(length: 9) == "TEXI0001\0" else {
            throw SceneInputError.unsupported("texture format")
        }
        let format = try input.integer()
        let flags = try input.integer()
        var storageWidth = try input.integer()
        let storageHeight = try input.integer()
        let width = try input.integer(), height = try input.integer()
        // Volume color lookup tables have an extra depth field. Their
        // logical width represents slices placed side by side.
        let depth = flags & 64 == 0 ? nil : try input.integer()
        if let depth {
            guard (1...256).contains(depth), storageWidth <= 16384,
                  width == storageWidth * depth, height == storageHeight,
                  flags & (4 | 32) == 0 else { throw SceneInputError.malformed("volume dimensions") }
            storageWidth = width
        }
        // The storage envelope may be padded up to a power of two even
        // when the actual mip is much smaller. Charge only decoded pixels.
        try checkStorage(storageWidth, storageHeight)
        try checkStorage(width, height)
        guard width <= storageWidth, height <= storageHeight else {
            throw SceneInputError.malformed("texture bounds")
        }
        _ = try input.integer() // content ID
        let version: Int
        switch try input.text(length: 9) {
        case "TEXB0001\0": version = 1
        case "TEXB0002\0": version = 2
        case "TEXB0003\0": version = 3
        case "TEXB0004\0": version = 4
        default: throw SceneInputError.unsupported("texture version")
        }
        let pageCount = try input.integer()
        guard (1...16).contains(pageCount) else { throw SceneInputError.limitExceeded("atlas page count") }
        let formatHint = version >= 3 ? try input.integer() : Int(UInt32.max)
        let videoFlag = version == 4 ? try input.integer() : 0
        guard videoFlag <= 1 else { throw SceneInputError.unsupported("video texture encoding") }
        if depth != nil {
            guard version == 4, format == 0, formatHint == 13, videoFlag == 0, pageCount == 1 else {
                throw SceneInputError.unsupported("volume texture layout")
            }
        }
        // Some exporters mark the image header (bit 5), while a TEXB0004
        // container can additionally select video with its own field.
        // https://deepwiki.com/notscuffed/repkg/4.1-texture-data-model
        if videoFlag == 1 || flags & 32 != 0 {
            guard flags & 4 == 0, pageCount == 1, try input.integer() == 1 else {
                throw SceneInputError.malformed("video texture count")
            }
            let movie = try Mip(input: &input, version: version)
            guard movie.width <= storageWidth, movie.height <= storageHeight,
                  input.position == bytes.endIndex else { throw SceneInputError.malformed("video texture") }
            return try .video(LocalMovie.validated(movie.unpack()))
        }
        guard [0, 4, 6, 7, 8, 9].contains(format) else {
            throw SceneInputError.unsupported("texture pixel format \(format)")
        }
        var levels = [[Mip]]()
        for _ in 0..<pageCount {
            let count = try input.integer()
            guard (1...16).contains(count) else { throw SceneInputError.malformed("texture mip count") }
            let streamable = flags & 4 != 0 && format == 0 && formatHint == Int(UInt32.max)
            let base = try Mip(input: &input, version: version, depth: depth, streamable: streamable)
            // Early sprite sheets can declare the frame dimensions here
            // instead of the dimensions of the atlas. Validate their frames
            // against each real page in the TEXS table below.
            guard flags & 4 != 0 || (base.width <= storageWidth && base.height <= storageHeight) else {
                throw SceneInputError.limitExceeded("atlas dimensions")
            }
            var mips = [base]
            var previous = base
            for _ in 1..<count {
                let next = try Mip(input: &input, version: version, depth: depth)
                guard next.width <= previous.width, next.height <= previous.height else {
                    throw SceneInputError.malformed("texture mip ordering")
                }
                mips.append(next)
                previous = next
            }
            levels.append(mips)
        }
        let originals = levels.map { $0[0] }
        var frames = try SceneTextureFrames.timeline(
            &input, end: bytes.endIndex, pages: originals.map { $0.size }
        )
        // Select the highest common mip that fits without inflating any larger
        // levels. This also bounds the sum of decoded pages for an animation.
        let channels = format == 9 ? 1 : (format == 8 ? 2 : 4)
        let available = min(budget, SceneArchive.resourceLimit)
        // Small masks, lookup tables and icons retain native precision.
        let preferred = originals[0].width * originals[0].height >= 1_048_576 ? preferredDivisor : 1
        let count = levels.map(\.count).min() ?? 1
        // Prefer an authored mip for static art. The original TEX geometry
        // still positions the layer. Packed LUTs must preserve their grid.
        let mip = frames.isEmpty && depth == nil ? levels[0].firstIndex {
            max($0.width, $0.height) <= maximumDimension
        } : nil
        let first = min(count - 1, max(mip ?? 0, preferred == 4 ? 2 : (preferred == 2 ? 1 : 0)))
        let fittingLevel = (first..<count).first(where: { index in
            levels.reduce(0) { $0 + $1[index].width * $1[index].height * channels } <= available
        })
        let level = fittingLevel ?? 0
        let pages = levels.map { $0[level] }
        var divisor = 1
        if preferred > 1, count == 1, frames.isEmpty, format == 0, [2, 13].contains(formatHint),
           depth == nil, width == pages[0].width, height == pages[0].height {
            let data = try pages[0].unpack()
            let small = try thumbnail(data, width: width, height: height, divisor: preferred, budget: available)
            let result = SceneTextureFrames(images: [small], frames: [], texFormat: format,
                                            logicalSize: CGSize(width: width, height: height))
            return try .texture(limited(result, to: maximumDimension))
        }
        let streamable = format == 0 && pages.allSatisfy { $0.decodedSize == $0.width * $0.height * 4 }
        let sampledAtlas = preferred > 1 && count == 1 && !frames.isEmpty &&
            (streamable || [4, 6, 7].contains(format)) && pages.allSatisfy {
                $0.width % preferred == 0 && $0.height % preferred == 0
            }
        if fittingLevel == nil || sampledAtlas {
            // Some animated sheets have no mip pyramid at all. Decode
            // directly into a smaller page, never allocating the full atlas.
            let expanded = pages.reduce(0) { $0 + $1.width * $1.height * 4 }
            guard !frames.isEmpty, formatHint == Int(UInt32.max), [0, 4, 6, 7].contains(format),
                  expanded <= 512 * 1024 * 1024,
                  let step = [2, 4].first(where: { step in
                      step >= preferred && expanded / (step * step) <= available &&
                          pages.allSatisfy { $0.width % step == 0 && $0.height % step == 0 }
                  }) else { throw SceneInputError.limitExceeded("atlas dimensions") }
            divisor = step
        }
        if level != 0 || divisor > 1 {
            frames = try frames.map { frame in
                let page = pages[frame.imageIndex]
                let selected = CGSize(width: page.width / divisor, height: page.height / divisor)
                return try frame.rescaled(from: originals[frame.imageIndex].size, to: selected)
            }
        }
        var images: [CGImage] = []
        for (index, base) in pages.enumerated() {
            let full = originals[index]
            if divisor > 1 {
                if format == 0 {
                    guard base.decodedSize == base.width * base.height * 4 else {
                        throw SceneInputError.unsupported("large atlas encoding")
                    }
                    let sampled = try sampleLZ4RGBA(base.bytes, width: base.width, height: base.height, step: divisor)
                    images.append(try texturePixels(sampled, format: 0, width: base.width / divisor,
                                                    height: base.height / divisor))
                } else {
                    let sampled = try sampleBlocks(base.unpack(), format: format, width: base.width,
                                                   height: base.height, step: divisor)
                    images.append(try texturePixels(sampled, format: 0, width: base.width / divisor,
                                                    height: base.height / divisor))
                }
                continue
            }
            let payload = try base.unpack()
            let targetWidth = frames.isEmpty ? (width * base.width + full.width - 1) / full.width : base.width
            let targetHeight = frames.isEmpty ? (height * base.height + full.height - 1) / full.height : base.height
            guard base.width >= targetWidth, base.height >= targetHeight else {
                throw SceneInputError.malformed("texture mip bounds")
            }
            // A valid raw pixel can start with the same three bytes as a JPEG.
            let exactRGBA = formatHint == Int(UInt32.max) && payload.count == base.width * base.height * 4
            if pages.count == 1, frames.isEmpty, version >= 3, !exactRGBA, LocalMovie.hasSignature(payload) {
                return try .video(LocalMovie.validated(payload))
            }
            let image: CGImage
            if format == 0, !exactRGBA, isRaster(payload) {
                let decoded = try raster(payload, budget: frames.isEmpty ? budget : base.width * base.height * 4,
                                         embedded: true)
                guard let first = decoded.images.first else { throw SceneInputError.malformed("empty raster") }
                if !decoded.frames.isEmpty {
                    guard frames.isEmpty, pages.count == 1, first.width == width, first.height == height else {
                        throw SceneInputError.unsupported("nested or padded raster animation")
                    }
                    return .texture(decoded)
                }
                if let depth, first.width != base.width {
                    image = try flattenVolume(first, width: base.width, height: base.height, depth: depth)
                } else {
                    image = first
                }
            } else {
                // A slice of a multi-level texture must not keep unrelated
                // mip levels alive when a data provider retains its bitmap.
                let copy = base.decodedSize == nil && (format == 0 || format == 8 || format == 9)
                let pixels = copy ? payload.withUnsafeBytes { Data($0) } : payload
                image = try texturePixels(pixels, format: format, width: base.width, height: base.height)
            }
            if targetWidth == image.width, targetHeight == image.height {
                images.append(image)
            } else {
                guard image.width == base.width, image.height == base.height,
                      let cropped = image.cropping(to: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight)) else {
                    throw SceneInputError.malformed("texture crop")
                }
                images.append(try detached(cropped))
            }
        }
        guard flags & 4 == 0 || !frames.isEmpty else {
            throw SceneInputError.malformed("missing sprite timeline")
        }
        // A single, unpadded TEX with neither edge flag wraps across its
        // border. Never wrap an atlas frame into adjacent sprites.
        let wraps = frames.isEmpty && flags & (2 | 8) == 0 && width == storageWidth && height == storageHeight
        // An authored mip changes the decoded pixels, not the page pivot.
        // The header envelope may be larger than the physical first mip.
        let padded = frames.isEmpty && (width != originals[0].width || height != originals[0].height)
        var result = SceneTextureFrames(images: images, frames: frames, texFormat: format,
                                        repeatsAtEdges: wraps, nearestSampling: flags & 1 != 0,
                                        logicalSize: frames.first?.displaySize ?? CGSize(width: width, height: height),
                                        pageSize: padded ? originals[0].size : nil)
        // A generated box reduction loses authored coverage. Only keep
        // the next unpadded level of a static, linearly filtered PNG when
        // both images fit. An unusable optional mip leaves the base intact.
        if additionalMipLimit > 0, level == 0, count > 1, depth == nil, frames.isEmpty,
           format == 0, formatHint == 13, !padded, !wraps, !result.nearestSampling,
           max(width, height) <= maximumDimension, let image = images.first {
            let next = levels[0][1]
            let spare = min(additionalMipLimit, available - image.bytesPerRow * image.height)
            if next.width == max(1, width / 2), next.height == max(1, height / 2),
               next.width * next.height * 4 <= spare,
               next.decodedSize == nil, isRaster(next.bytes),
               let decoded = try? raster(next.bytes, budget: spare, embedded: true),
               decoded.frames.isEmpty, let half = decoded.images.first,
               half.width == next.width, half.height == next.height, half.bytesPerRow <= spare / half.height {
                result.halfSizeImage = half
            }
        }
        return try .texture(depth == nil ? limited(result, to: maximumDimension) : result)
    }

    private struct Mip {
        let width: Int
        let height: Int
        let bytes: Data
        let decodedSize: Int?
        var size: CGSize { CGSize(width: width, height: height) }

        init(input: inout BinaryInput, version: Int, depth: Int? = nil, streamable: Bool = false) throws {
            width = try input.integer() * (depth ?? 1)
            height = try input.integer()
            if let depth, try input.integer() != depth {
                throw SceneInputError.malformed("volume mip depth")
            }
            try checkStorage(width, height)
            let encoding = version == 1 ? 0 : try input.integer()
            let raw = version == 1 ? 0 : try input.integer()
            let size = try input.integer()
            guard size > 0, size <= SceneArchive.resourceLimit,
                  raw <= SceneArchive.resourceLimit || (streamable && raw == width * height * 4) else {
                throw SceneInputError.limitExceeded("texture payload")
            }
            switch encoding {
            case 0 where raw == 0 || raw == size: decodedSize = nil
            case 1 where raw > 0 && raw <= size * 256: decodedSize = raw
            default: throw SceneInputError.malformed("texture encoding")
            }
            bytes = try input.take(size)
        }

        func unpack() throws -> Data {
            guard let decodedSize else { return bytes }
            guard decodedSize <= SceneArchive.resourceLimit else { throw SceneInputError.limitExceeded("texture payload") }
            // An extra byte distinguishes a complete block from a buffer filled
            // by an unexpectedly long stream. The framework handles raw LZ4.
            var result = Data(count: decodedSize + 1)
            let length = result.withUnsafeMutableBytes { target in
                bytes.withUnsafeBytes { source in
                    compression_decode_buffer(
                        target.bindMemory(to: UInt8.self).baseAddress!, target.count,
                        source.bindMemory(to: UInt8.self).baseAddress!, source.count,
                        nil, COMPRESSION_LZ4_RAW
                    )
                }
            }
            guard length == decodedSize else { throw SceneInputError.malformed("LZ4 texture") }
            result.removeLast()
            return result
        }
    }

    private static func checkStorage(_ width: Int, _ height: Int) throws {
        guard (1...16384).contains(width), (1...16384).contains(height),
              width * height <= 64 * 1024 * 1024 else {
            throw SceneInputError.limitExceeded("texture dimensions")
        }
    }

    static func checkSize(_ width: Int, _ height: Int) throws {
        try checkStorage(width, height)
        guard width * height <= 32 * 1024 * 1024 else {
            throw SceneInputError.limitExceeded("texture dimensions")
        }
    }

    private static func isRaster(_ bytes: Data) -> Bool {
        bytes.starts(with: [0x89, 80, 78, 71, 13, 10, 26, 10]) ||
            bytes.starts(with: [0xff, 0xd8, 0xff]) ||
            bytes.starts(with: "GIF87a".utf8) || bytes.starts(with: "GIF89a".utf8) ||
            (bytes.starts(with: "RIFF".utf8) && bytes.dropFirst(8).starts(with: "WEBP".utf8))
    }

    /// A volume's PNG can stack the slices vertically. Rearrange whole
    /// rows, preserving the color and alpha layout of the detached raster.
    private static func flattenVolume(_ image: CGImage, width: Int, height: Int, depth: Int) throws -> CGImage {
        let row = width * 4, slice = row / depth
        guard image.width * depth == width, image.height == height * depth,
              image.bitsPerPixel == 32, image.bytesPerRow == slice,
              let provider = image.dataProvider?.data, CFDataGetLength(provider) >= row * height,
              let source = CFDataGetBytePtr(provider), let space = image.colorSpace else {
            throw SceneInputError.malformed("volume raster")
        }
        var data = Data(count: row * height)
        data.withUnsafeMutableBytes { pixels in
            guard let destination = pixels.baseAddress else { return }
            for z in 0..<depth {
                for y in 0..<height {
                    destination.advanced(by: y * row + z * slice)
                        .copyMemory(from: source.advanced(by: (z * height + y) * slice), byteCount: slice)
                }
            }
        }
        guard let pixels = CGDataProvider(data: data as CFData),
              let flat = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                 bytesPerRow: row, space: space, bitmapInfo: image.bitmapInfo, provider: pixels,
                                 decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            throw SceneInputError.malformed("volume pixels")
        }
        return flat
    }

    private static func thumbnail(_ data: Data, width: Int, height: Int, divisor: Int, budget: Int) throws -> CGImage {
        try checkSize(width, height)
        let maxWidth = (width + divisor - 1) / divisor
        let maxHeight = (height + divisor - 1) / divisor
        guard maxWidth * maxHeight * 4 <= budget else {
            throw SceneInputError.limitExceeded("thumbnail dimensions")
        }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard isRaster(data), let source = CGImageSourceCreateWithData(data as CFData, options),
              CGImageSourceGetCount(source) == 1,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              info[kCGImagePropertyPixelWidth] as? Int == width,
              info[kCGImagePropertyPixelHeight] as? Int == height else {
            throw SceneInputError.malformed("thumbnail source")
        }
        let settings: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: false,
            kCGImageSourceThumbnailMaxPixelSize: max(maxWidth, maxHeight)
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, settings as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              image.width > 0, image.height > 0, image.width <= maxWidth, image.height <= maxHeight,
              image.bytesPerRow <= SceneArchive.resourceLimit / image.height else {
            throw SceneInputError.malformed("texture thumbnail")
        }
        return try detached(image, embedded: true)
    }

    private static func raster(_ bytes: Data, budget: Int, embedded: Bool = false) throws -> SceneTextureFrames {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(bytes as CFData, options) else {
            throw SceneInputError.malformed("raster image")
        }
        let count = CGImageSourceGetCount(source)
        guard (1...256).contains(count), count == 1 || bytes.count <= 32 * 1024 * 1024 else {
            throw SceneInputError.limitExceeded("raster animation")
        }
        var remaining = budget
        var images = [CGImage]()
        var frames = [SceneTextureFrames.Frame]()
        for index in 0..<count {
            guard let info = CGImageSourceCopyPropertiesAtIndex(source, index, options) as? [CFString: Any],
                  let width = info[kCGImagePropertyPixelWidth] as? Int,
                  let height = info[kCGImagePropertyPixelHeight] as? Int else {
                throw SceneInputError.malformed("raster image")
            }
            try checkSize(width, height)
            remaining -= width * height * 4
            guard remaining >= 0, count == 1 || (width <= 8192 && height <= 8192) else {
                throw SceneInputError.limitExceeded("raster dimensions or memory")
            }
            guard let image = CGImageSourceCreateImageAtIndex(source, index, options),
                  CGImageSourceGetStatusAtIndex(source, index) == .statusComplete,
                  image.width == width, image.height == height,
                  image.bytesPerRow <= SceneArchive.resourceLimit / height else {
                throw SceneInputError.malformed("raster pixels")
            }
            images.append(try detached(image, embedded: embedded))
            if count > 1 {
                let rect = CGRect(x: 0, y: 0, width: width, height: height)
                guard frames.first == nil || frames.first?.rect == rect else {
                    throw SceneInputError.unsupported("partial raster frames")
                }
                frames.append(try .init(imageIndex: index, rect: rect, orientation: .up, displaySize: rect.size,
                                        duration: frameDuration(info)))
            }
        }
        return SceneTextureFrames(images: images, frames: frames)
    }

    /// Reduce single-level artwork once at load time. Keep atlas coordinates
    /// and animation timing in authored space. If a subpixel tile would vanish,
    /// keep that atlas intact rather than dropping a frame or the whole scene.
    private static func limited(_ source: SceneTextureFrames, to limit: Int) throws -> SceneTextureFrames {
        guard let first = source.images.first,
              source.images.contains(where: { max($0.width, $0.height) > limit }) else { return source }
        let sizes = source.images.map { image in
            let ratio = min(1, CGFloat(limit) / CGFloat(max(image.width, image.height)))
            return CGSize(width: max(1, (CGFloat(image.width) * ratio).rounded()),
                          height: max(1, (CGFloat(image.height) * ratio).rounded()))
        }
        var frames: [SceneTextureFrames.Frame] = []
        for frame in source.frames {
            let image = source.images[frame.imageIndex]
            let original = CGSize(width: image.width, height: image.height)
            guard let scaled = try? frame.rescaled(from: original, to: sizes[frame.imageIndex]) else { return source }
            frames.append(scaled)
        }
        let images = try zip(source.images, sizes).map { image, size in
            guard size != CGSize(width: image.width, height: image.height) else { return image }
            return try detached(image, embedded: source.texFormat != nil, size: size, nearest: source.nearestSampling)
        }
        return SceneTextureFrames(images: images, frames: frames, texFormat: source.texFormat,
                                  repeatsAtEdges: source.repeatsAtEdges, nearestSampling: source.nearestSampling,
                                  logicalSize: source.logicalSize ?? CGSize(width: first.width, height: first.height),
                                  pageSize: source.pageSize)
    }

    private static func frameDuration(_ properties: [CFString: Any]) throws -> Double {
        let keys = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime)
        ]
        for (key, raw, standard) in keys {
            guard let fields = properties[key] as? [CFString: Any],
                  let interval = (fields[raw] ?? fields[standard]) as? NSNumber else { continue }
            let seconds = interval.doubleValue
            guard seconds.isFinite, seconds >= 0 else { throw SceneInputError.malformed("raster timing") }
            return min(655.35, max(0.01, seconds))
        }
        return 0.1
    }

    /// ImageIO can retain a whole encoded file, and a crop can keep the entire
    /// parent bitmap alive. Give the renderer only the pixels it budgets for.
    private static func detached(_ image: CGImage, embedded: Bool = false,
                                 size: CGSize? = nil, nearest: Bool = false) throws -> CGImage {
        let width = size.map { Int($0.width) } ?? image.width
        let height = size.map { Int($0.height) } ?? image.height
        // An RGB bitmap inside a TEX carries shader inputs, even when the
        // embedded JPEG/PNG has an ICC profile. Preserve the channel numbers
        // through the copy. Standalone artwork still uses ImageIO color matching.
        let space = CGColorSpaceCreateDeviceRGB()
        let bitmap: CGImage
        if embedded, image.colorSpace?.model == .rgb {
            guard let untagged = image.copy(colorSpace: space) else { throw SceneInputError.malformed("texture RGB") }
            bitmap = untagged
        } else {
            bitmap = image
        }
        guard let context = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw SceneInputError.malformed("raster bitmap") }
        context.setBlendMode(.copy)
        if size != nil { context.interpolationQuality = nearest ? .none : .high }
        context.draw(bitmap, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let result = context.makeImage() else { throw SceneInputError.malformed("raster bitmap") }
        return result
    }
}
