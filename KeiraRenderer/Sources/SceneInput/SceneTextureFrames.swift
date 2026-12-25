// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import ImageIO

/// A static texture has one image and no frame records. Animated frames
/// reference shared atlas pages, so repeated frames don't copy pixel buffers.
public struct SceneTextureFrames: Sendable {
    package internal(set) var generatedNoise = false
    public let images: [CGImage]
    public let frames: [Frame]
    /// Original TEX pixel format. Normal map channels depend on the
    /// encoding even after the pixels are decoded into a CGImage.
    public internal(set) var texFormat: Int? = nil
    public internal(set) var repeatsAtEdges = false
    /// The point-filter flag is independent of atlas and wrap modes.
    public internal(set) var nearestSampling = false
    /// Authored extent when the selected mip is smaller than the full image.
    public internal(set) var logicalSize: CGSize? = nil
    /// Original physical mip dimensions for a static image cropped at its
    /// top-left origin. Only the logical pixels are retained in memory.
    public internal(set) var pageSize: CGSize? = nil
    /// A static TEX can carry different transparency in its authored
    /// half-resolution image. Keep it separate from animation pages.
    public internal(set) var halfSizeImage: CGImage? = nil

    public struct Frame: Sendable {
        public let imageIndex: Int
        /// Whole pixels, measured from the top left of the atlas.
        public let rect: CGRect
        /// Apply after cropping the atlas to recover authored orientation.
        public let orientation: CGImagePropertyOrientation
        public let displaySize: CGSize
        /// Seconds to display this frame.
        public let duration: Double

        func rescaled(from original: CGSize, to selected: CGSize) throws -> Self {
            let sx = selected.width / original.width, sy = selected.height / original.height
            let x = (rect.minX * sx).rounded(), y = (rect.minY * sy).rounded()
            let w = (rect.maxX * sx).rounded() - x, h = (rect.maxY * sy).rounded() - y
            guard w > 0, h > 0 else { throw SceneInputError.limitExceeded("sprite mip resolution") }
            return Self(imageIndex: imageIndex, rect: CGRect(x: x, y: y, width: w, height: h),
                        orientation: orientation, displaySize: displaySize, duration: duration)
        }
    }

    // TEXS version distinctions documented in the MIT extractor's format notes.
    // https://deepwiki.com/notscuffed/repkg/4.2-reading-textures
    static func timeline(
        _ input: inout BinaryInput, end: Int, pages: [CGSize]
    ) throws -> [Frame] {
        if input.position == end {
            guard pages.count == 1 else { throw SceneInputError.unsupported("texture array") }
            return []
        }
        let tag = try input.text(length: 9)
        guard ["TEXS0001\0", "TEXS0002\0", "TEXS0003\0"].contains(tag) else {
            throw SceneInputError.unsupported("texture animation version")
        }
        let count = try input.integer()
        guard (1...4096).contains(count) else { throw SceneInputError.limitExceeded("sprite frame count") }
        var size: CGSize?
        if tag == "TEXS0003\0" {
            let width = try input.integer(), height = try input.integer()
            try SceneTexture.checkSize(width, height)
            size = CGSize(width: width, height: height)
        }
        guard end - input.position == count * 32 else { throw SceneInputError.malformed("sprite table") }
        var frames = [Frame]()
        var elapsed = 0.0
        var grid: (width: CGFloat, height: CGFloat, columns: Int, stride: Int)?
        for record in 0..<count {
            let index = try input.integer()
            let duration = Double(Float(bitPattern: UInt32(try input.integer())))
            elapsed += duration
            guard pages.indices.contains(index), duration.isFinite,
                  (0.001...3600).contains(duration) || (count > 1 && duration == 0),
                  elapsed <= 86400 else { throw SceneInputError.malformed("sprite index or duration") }
            // Signed basis vectors describe the stored direction of the frame's
            // logical right and down edges, measured from its top-left corner.
            var coordinates = [CGFloat]()
            for _ in 0..<6 {
                let word = UInt32(try input.integer())
                let value = tag == "TEXS0001\0" ? CGFloat(Int32(bitPattern: word)) : CGFloat(Float(bitPattern: word))
                guard value.isFinite, abs(value) <= 16384 else {
                    throw SceneInputError.malformed("sprite coordinate")
                }
                coordinates.append(value)
            }
            let ux = coordinates[2], uy = coordinates[3], vx = coordinates[4], vy = coordinates[5]
            let orientation: CGImagePropertyOrientation
            if uy == 0, vx == 0, ux != 0, vy != 0 {
                if ux > 0 { orientation = vy > 0 ? .up : .downMirrored }
                else { orientation = vy > 0 ? .upMirrored : .down }
            } else if ux == 0, vy == 0, uy != 0, vx != 0 {
                if uy > 0 { orientation = vx > 0 ? .leftMirrored : .left }
                else { orientation = vx > 0 ? .right : .rightMirrored }
            } else {
                throw SceneInputError.unsupported("skewed or empty sprite")
            }
            // Regular grids may divide an atlas into a non-integral number
            // of pixels per cell. TEXS0003 also provides the whole-pixel
            // display size. Round the origin and use that authored extent,
            // never round a cell outwards into the next sprite.
            let exact = CGSize(width: abs(ux + uy), height: abs(vx + vy))
            let display = size ?? exact
            var cell = CGRect(x: coordinates[0], y: coordinates[1], width: ux + vx, height: uy + vy).standardized
            let fractional = exact.width != floor(exact.width) || exact.height != floor(exact.height)
            // In some equal-cell sheets a rounded-up width causes the
            // exporter to wrap one column early and put the last row outside
            // the page. Only reconstruct a complete grid if every record
            // follows that exact row-major pattern.
            if record == 0, fractional, pages.count == 1, tag == "TEXS0003\0",
               exact.width >= 1, exact.height >= 1, cell.origin == .zero {
                let columns = Int((pages[0].width / exact.width).rounded())
                let rows = Int((pages[0].height / exact.height).rounded())
                let stride = Int(pages[0].width / exact.width)
                if columns * rows == count, stride > 0, stride + 1 == columns,
                   exact.width * CGFloat(columns) - pages[0].width > 0.0001,
                   abs(exact.width * CGFloat(columns) - pages[0].width) <= 0.5,
                   abs(exact.height * CGFloat(rows) - pages[0].height) <= 0.5 {
                    grid = (exact.width, exact.height, columns, stride)
                }
            }
            if let grid {
                guard orientation == .up, exact.width == grid.width, exact.height == grid.height,
                      abs(cell.minX - CGFloat(record % grid.stride) * grid.width) < 0.01,
                      abs(cell.minY - CGFloat(record / grid.stride) * grid.height) < 0.01 else {
                    throw SceneInputError.malformed("sprite grid")
                }
                cell.origin = CGPoint(x: CGFloat(record % grid.columns) * grid.width,
                                      y: CGFloat(record / grid.columns) * grid.height)
            }
            guard floor(exact.width) == display.width, floor(exact.height) == display.height,
                  (fractional && tag == "TEXS0003\0") ||
                    (cell.minX == floor(cell.minX) && cell.minY == floor(cell.minY)),
                  cell.minX >= 0, cell.minY >= 0, cell.maxX <= pages[index].width + 0.5,
                  cell.maxY <= pages[index].height + 0.5 else {
                throw SceneInputError.malformed("sprite coordinate")
            }
            let rect = CGRect(x: cell.minX.rounded(), y: cell.minY.rounded(),
                              width: floor(cell.width), height: floor(cell.height))
            guard rect.origin.x >= 0, rect.origin.y >= 0, rect.size.width > 0, rect.size.height > 0,
                  rect.maxX <= pages[index].width, rect.maxY <= pages[index].height,
                  size == nil || size == display else {
                throw SceneInputError.malformed("sprite bounds")
            }
            size = display
            frames.append(Frame(imageIndex: index, rect: rect, orientation: orientation,
                                displaySize: display, duration: duration))
        }
        // Some particle grids have no timing at all. Expose one normalized
        // cycle so a particle can traverse it over its own lifetime. A timed
        // sequence may instead contain zero-length transition records.
        if elapsed == 0 {
            return frames.map { frame in
                Frame(imageIndex: frame.imageIndex, rect: frame.rect, orientation: frame.orientation,
                      displaySize: frame.displaySize, duration: 1 / Double(count))
            }
        }
        return frames.filter { $0.duration > 0 }
    }
}
