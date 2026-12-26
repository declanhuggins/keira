// SPDX-License-Identifier: MIT

import CoreText
import Foundation
import SceneFontRaster

/// An unconstrained, single-run scene label. Preserve Core Text's pair spacing
/// while advancing the pen in whole scene pixels. Shaped paragraphs and
/// non-Latin scripts use the regular Core Text drawing path.
struct SceneGlyphLine {
    let glyphs: [CGGlyph]
    private let characters: [UniChar]
    private let line: CTLine
    let positions: [CGPoint]
    let size: CGSize
    private let side: Int32
    private let trailingSpace: Bool

    static func emSize(points: Double) -> Double {
        // The scene font request stores 1/64 points at 300 dpi.
        floor(min(points, 256) * 64) / 64 * (300.0 / 72)
    }

    init?(_ line: CTLine, text: String, font: CTFont, alignment: String) {
        let count = text.utf16.count
        guard (1...4096).contains(count),
              text.utf16.allSatisfy({ (32...126).contains($0) || (160...255).contains($0) }),
              CTLineGetGlyphCount(line) == count else { return nil }
        self.line = line
        characters = Array(text.utf16)
        var indices = [CGGlyph](repeating: 0, count: count)
        var advances = [CGSize](repeating: .zero, count: count)
        var boxes = [CGRect](repeating: .zero, count: count)
        guard KeiraLabelMetrics(font, line, characters, count, &indices, &advances, &boxes) else { return nil }
        var pen: CGFloat = 0
        var edge: CGFloat = 0
        var left: CGFloat = 0
        var origins: [CGPoint] = []
        let ascent = ceil(CTFontGetAscent(font))
        let descent = ceil(CTFontGetDescent(font))
        // Allow a substitute to extend beyond either primary font metric
        // while keeping the baseline at the same offset from the anchor.
        var extra: CGFloat = 0
        for i in indices.indices where indices[i] == 0 {
            extra = max(extra, boxes[i].maxY - ascent, -boxes[i].minY - descent)
        }
        let height = 2 * ceil(ascent / 2 + descent + 2 + extra)
        let baseline = height / 2 - floor(ascent / 2)
        for i in indices.indices {
            guard advances[i].width.isFinite, boxes[i].maxX.isFinite else { return nil }
            origins.append(CGPoint(x: pen, y: baseline))
            left = min(left, pen + boxes[i].minX)
            edge = max(edge, pen + boxes[i].maxX)
            pen += floor(advances[i].width + 0.0001)
        }
        trailingSpace = text.last == " "
        if trailingSpace { edge = pen }
        side = alignment == "left" ? -1 : alignment == "right" ? 1 : 0
        let width: CGFloat
        let inset: CGFloat
        switch alignment {
        case "left":
            width = ceil(max(edge, pen) - left) + 2
            inset = 0
        case "right":
            width = ceil(max(edge, pen) - left) + 2
            inset = width - edge.rounded()
        default:
            width = 2 * (ceil((edge - left) / 2) + 2)
            inset = width / 2 - ceil(edge.rounded() / 2)
        }
        guard width > 0, height > 0, width <= 8192, height <= 8192, width * height <= 4_194_304 else { return nil }
        for i in origins.indices { origins[i].x += inset }
        glyphs = indices
        positions = origins
        size = CGSize(width: width, height: height)
    }

    func draw(font: CTFont, context: CGContext, data: Data? = nil) {
        if let data, KeiraDrawGlyphRun(context, data as CFData, CTFontGetSize(font),
                                        glyphs, positions, characters, glyphs.count, side,
                                        size.width * CGFloat(side + 1) / 2, size.height / 2,
                                        trailingSpace) { return }
        context.setShouldSmoothFonts(false)
        context.setFillColor(gray: 1, alpha: 1)
        if glyphs.contains(0) {
            context.textPosition = positions[0]
            CTLineDraw(line, context)
        } else {
            CTFontDrawGlyphs(font, glyphs, positions, glyphs.count, context)
        }
    }
}
