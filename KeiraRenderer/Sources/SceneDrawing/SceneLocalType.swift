// SPDX-License-Identifier: MIT
import CoreText
import Foundation

/// Resolve a finite set of shared faces without installing or registering fonts.
/// Prefer a local copy of the requested face. Scale the macOS alternative to
/// the approximate advance of a clock containing all ten digits and a colon.
enum SceneLocalType {
    static func face(_ name: String, size: CGFloat) -> CTFont? {
        let original: String, alternative: String, advance: CGFloat
        switch name.lowercased() {
        case "fonts/alcubierre.otf": (original, alternative, advance) = ("Alcubierre", "HelveticaNeue-Thin", 4.83)
        case "fonts/atami-regular.otf": (original, alternative, advance) = ("Atami-Regular", "AvenirNext-Regular", 5.91)
        case "fonts/robotomono-regular.ttf": (original, alternative, advance) = ("RobotoMono-Regular", "Menlo", 6.60)
        case "fonts/monofur-pk7og.ttf": (original, alternative, advance) = ("Monofur", "Menlo", 5.50)
        case "fonts/8bitoperatorplus8-regular.ttf": (original, alternative, advance) = ("8-bitOperatorPlus8-Regular", "Monaco", 6.16)
        case "fonts/spincycle_3d_ot.otf": (original, alternative, advance) = ("SpinCycle3DOT", "Arial-Black", 6.56)
        case "fonts/blackout 2 am.ttf": (original, alternative, advance) = ("Blackout2AM", "Impact", 5.76)
        case "fonts/kust.ttf": (original, alternative, advance) = ("Kust", "Chalkduster", 4.75)
        case "fonts/summer85.ttf": (original, alternative, advance) = ("Summer85", "HelveticaNeue-BoldItalic", 5.13)
        case "fonts/lazer84.ttf": (original, alternative, advance) = ("lazer84", "BrushScriptMT", 5.22)
        case "fonts/cursedtimerulil-aznm.ttf": (original, alternative, advance) = ("CursedTimerULiL", "Menlo", 6.87)
        case "fonts/segment7standard.otf": (original, alternative, advance) = ("Segment7Standard", "Menlo", 6.43)
        default: return nil
        }
        let requested = CTFontCreateWithName(original as CFString, size, nil)
        if (CTFontCopyPostScriptName(requested) as String).caseInsensitiveCompare(original) == .orderedSame {
            return requested
        }
        let substitute = CTFontCreateWithName(alternative as CFString, size, nil)
        let sample = NSAttributedString(string: "0123456789:", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): substitute
        ])
        let width = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(sample), nil, nil, nil)
        guard width > 0 else { return nil }
        var matrix = CGAffineTransform(scaleX: min(1.25, max(0.65, advance * size / width)), y: 1)
        return CTFontCreateCopyWithAttributes(substitute, size, &matrix, nil)
    }
}

/// Preserve the display style of numeric clocks when a system face supplies
/// the text metrics. Mixed strings and wrapped text stay on the shaping path.
enum SceneClockStyle {
    case pixel, segments, outline

    init?(name: String, font: CTFont) {
        let face = CTFontCopyPostScriptName(font) as String
        switch name.lowercased() {
        case "fonts/8bitoperatorplus8-regular.ttf" where face == "Monaco": self = .pixel
        case "fonts/cursedtimerulil-aznm.ttf", "fonts/segment7standard.otf":
            guard face == "Menlo-Regular" else { return nil }
            self = .segments
        case "fonts/spincycle_3d_ot.otf" where face == "Arial-Black": self = .outline
        default: return nil
        }
    }

    func draw(_ text: String, in context: CGContext) -> Bool {
        let digits = Array(text.utf8)
        guard !digits.isEmpty, digits.allSatisfy({ (48...58).contains($0) || $0 == 32 }) else { return false }
        let units = digits.reduce(0) { $0 + ($1 == 58 ? 3 : 6) }
        let fit = min(CGFloat(context.width - 2) / CGFloat(units), CGFloat(context.height) / 9)
        let scale = self == .pixel ? fit * 0.85 : fit
        guard scale > 0 else { return false }
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: (CGFloat(context.width) - CGFloat(units) * scale) / 2,
                            y: (CGFloat(context.height) + 7 * scale) / 2)
        context.scaleBy(x: scale, y: -scale)
        context.setFillColor(gray: 1, alpha: 1)
        context.setStrokeColor(gray: 1, alpha: 1)
        for digit in digits {
            if digit == 58 {
                for y in [2, 5] { context.fill(CGRect(x: 1, y: y, width: 1, height: 1)) }
            } else if digit != 32 {
                let index = Int(digit - 48)
                if self == .pixel { pixelDigit(index, in: context) }
                else { segmentDigit(index, in: context) }
            }
            context.translateBy(x: digit == 58 ? 3 : 6, y: 0)
        }
        return true
    }

    private func pixelDigit(_ digit: Int, in context: CGContext) {
        let grid = [
            [14,17,19,21,25,17,14], [4,12,4,4,4,4,14], [14,17,1,2,4,8,31],
            [30,1,1,14,1,1,30], [2,6,10,18,31,2,2], [31,16,16,30,1,1,30],
            [6,8,16,30,17,17,14], [31,1,2,4,8,8,8], [14,17,17,14,17,17,14], [14,17,17,15,1,2,12]
        ]
        context.setShouldAntialias(false)
        for (row, mask) in grid[digit].enumerated() {
            for column in 0..<5 where mask & (16 >> column) != 0 {
                context.fill(CGRect(x: column, y: row, width: 1, height: 1))
            }
        }
    }

    private func segmentDigit(_ digit: Int, in context: CGContext) {
        let mask = [63, 6, 91, 79, 102, 109, 125, 7, 127, 111][digit]
        let bars: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (1, 0.55, 4, 0.55), (4.45, 1, 4.45, 3.15), (4.45, 3.85, 4.45, 6),
            (1, 6.45, 4, 6.45), (0.55, 3.85, 0.55, 6), (0.55, 1, 0.55, 3.15), (1, 3.5, 4, 3.5)
        ]
        context.setLineCap(.round)
        context.setLineWidth(self == .outline ? 0.22 : 0.83)
        for (index, bar) in bars.enumerated() where mask & (1 << index) != 0 {
            let (x, y, endX, endY) = bar
            if self == .outline {
                let bounds = CGRect(x: x, y: y, width: endX - x, height: endY - y)
                context.stroke(bounds.insetBy(dx: -0.33, dy: -0.33))
            } else {
                context.move(to: CGPoint(x: x, y: y))
                context.addLine(to: CGPoint(x: endX, y: endY))
                context.strokePath()
            }
        }
    }
}
