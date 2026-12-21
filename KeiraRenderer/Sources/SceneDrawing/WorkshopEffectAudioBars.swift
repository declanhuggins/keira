// SPDX-License-Identifier: MIT

import CoreImage

/// A bounded local visualization of stereo bands supplied by the host. No
/// capture or input source is opened by an effect. Rasterize one small bitmap
/// rather than building a deep tree of per-bar Core Image compositions.
final class WorkshopAudioBars {
    private enum Shape: Int {
        case bottom, top, left, right, inward, outward, centeredHorizontal, centeredVertical, stereoHorizontal, stereoVertical
    }

    private let color, opacity, count, spacing, bounds, gain, radius, angles: Track
    private let shape: Shape
    private let intersect: Bool
    private let clipLow, smoothCurve: Bool
    private let softEdges: Track?
    private let resolution: Int

    init(passes: [Object], bindings: Bindings) throws {
        guard passes.count == 1, let values = passes[0]["constantshadervalues"] as? Object,
              let flags = (passes[0].present("combos") ?? Object()) as? Object,
              values.count <= 64, flags.count <= 64 else { throw SceneDrawingError.invalid("spectrum bars") }
        try passes[0].rejectActive(["textures", "command", "target", "bind"])
        let bins = try bindings.scalar(flags, "RESOLUTION", 32)
        guard [16.0, 32.0, 64.0].contains(bins) else { throw SceneDrawingError.invalid("spectrum resolution") }
        resolution = Int(bins)
        let alpha = values["Bar Opacity"] == nil ? "ui_editor_properties_opacity" : "Bar Opacity"
        let limits = values["Bar Bounds"] == nil ? "Lower/Upper Bar Bounds" : "Bar Bounds"
        color = try bindings.track(values, "Bar Color", .white, count: 3)
        opacity = try bindings.track(values, alpha, .white)
        count = try bindings.track(values, "Bar Count", Vector(repeating: 32))
        spacing = try bindings.track(values, "Bar Spacing", Vector(repeating: 0.1))
        bounds = try bindings.track(values, limits, Vector(0, 1, 0, 0), count: 2)
        gain = try bindings.track(values, "Volume Factor", .white)
        radius = try bindings.track(values, "Radius", .white)
        angles = try bindings.track(values, "Circle Start/End Angles", Vector(0, 360, 0, 0), count: 2)
        let radial = values.present("Circle Start/End Angles") != nil || values.present("Radius") != nil
        guard let position = Int(exactly: try bindings.scalar(flags, "SHAPE", radial ? 5 : 0)),
              let shape = Shape(rawValue: position) else { throw SceneDrawingError.invalid("spectrum shape") }
        self.shape = shape
        intersect = try bindings.scalar(flags, "TRANSPARENCY", 1) == 4
        clipLow = try bindings.scalar(flags, "CLIP_LOW") != 0
        smoothCurve = try bindings.scalar(flags, "A_SMOOTH_CURVE") != 0
        softEdges = try bindings.scalar(flags, "ANTIALIAS") == 0 ? nil
            : bindings.track(values, "Anti-alias blurring", Vector(0.02, 0.02, 0, 0), count: 2)
    }

    func hasBaseline(at time: Double) -> Bool {
        !clipLow && bounds.at(time).x > 0 && opacity.at(time).x > 0
    }

    /// Keep channel peaks, then sample the spectrum at the leading edge
    /// of each bar or continuously across the width of a smooth curve.
    private func levels(_ spectrum: [Float], samples: Int, divisions: Double) -> [SIMD2<Double>] {
        guard !spectrum.isEmpty else { return Array(repeating: .zero, count: samples) }
        let group = 64 / resolution
        var bands = [SIMD2<Double>](repeating: .zero, count: resolution)
        for index in 0..<64 {
            let band = index / group
            // The host sends transient peaks up to six. Keep that headroom
            // through band grouping, interpolation and the authored gain.
            bands[band].x = max(bands[band].x, min(6, Double(spectrum[index])))
            bands[band].y = max(bands[band].y, min(6, Double(spectrum[64 + index])))
        }
        return (0..<samples).map { i in
            let position = (Double(i) + (smoothCurve ? 0.5 : 0)) * Double(resolution) / divisions
            let lower = Int(position) % resolution
            let fraction = position - floor(position)
            let blend = fraction * fraction * (3 - 2 * fraction)
            return bands[lower] + (bands[(lower + 1) % resolution] - bands[lower]) * blend
        }
    }

    func apply(to input: CIImage, time: Double, spectrum: [Float], implicitBackdrop: Bool = false) throws -> CIImage {
        let rect = input.extent
        guard (1...16384).contains(rect.width), (1...16384).contains(rect.height),
              rect.width * rect.height <= 16_777_216, rect.minX.isFinite, rect.minY.isFinite else {
            throw SceneDrawingError.budget("spectrum dimensions")
        }
        let clear = CIImage(color: .clear).cropped(to: rect)
        guard spectrum.isEmpty || (spectrum.count == 128 && spectrum.allSatisfy(\.isFinite)) else {
            throw SceneDrawingError.invalid("spectrum samples")
        }
        if (spectrum.isEmpty || !spectrum.contains(where: { $0 > 0 })) && !hasBaseline(at: time) { return clear }
        let tint = color.at(time)
        let alpha = opacity.at(time).x.clamped(to: 0...1)
        guard alpha > 0 else { return clear }
        let barCount = count.at(time).x.clamped(to: 1...128)
        let spacing = smoothCurve ? 0 : spacing.at(time).x.clamped(to: 0...1)
        let volume = gain.at(time).x.clamped(to: 0...32)
        let range = bounds.at(time)
        let low = range.x.clamped(to: 0...1), high = range.y.clamped(to: 0...1)
        let radial = shape == .inward || shape == .outward
        let horizontal = [.left, .right, .centeredHorizontal, .stereoHorizontal].contains(shape)
        // A fractional last bar remains clipped at the edge. Keep narrow
        // authored gaps legible on magnified layers within 1024 × 256 pixels.
        let detail = !radial && spacing > 0 ? min(1024, Int(ceil(barCount * 12))) : 0
        let width = max(horizontal ? 0 : detail, min(horizontal ? 256 : 512, max(64, Int(rect.width.rounded(.up)))))
        let height = max(horizontal ? detail : 0, min(radial || horizontal ? 512 : 256, max(64, Int(rect.height.rounded(.up)))))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw SceneDrawingError.budget("spectrum pixels")
        }
        let w = Double(width), h = Double(height)
        context.clear(CGRect(x: 0, y: 0, width: w, height: h))
        context.setFillColor(red: tint.x.clamped(to: 0...1), green: tint.y.clamped(to: 0...1),
                             blue: tint.z.clamped(to: 0...1), alpha: alpha)
        let span = angles.at(time)
        let start = span.x.truncatingRemainder(dividingBy: 360) * .pi / 180
        let arc = (span.y - span.x).clamped(to: -360...360) * .pi / 180
        let outer = min(w, h) * 0.5
        let inner = outer * radius.at(time).x.clamped(to: 0...2) * 0.45
        let spanPixels = horizontal ? h : w
        let divisions = smoothCurve ? spanPixels : barCount
        let samples = Int(ceil(divisions))
        let pitch = spanPixels / divisions
        let softness = softEdges?.at(time)
        let gapBlur = spacing > 0 ? (softness?.x ?? 0).clamped(to: 0...0.1) * pitch * 0.5 : 0
        let tipBlur = (softness?.y ?? 0).clamped(to: 0...0.1) * 0.05
        let floorLevel = clipLow ? low : 0
        func amplitude(_ input: Double) -> Double {
            (low + (high - low) * input * volume).clamped(to: 0...1)
        }
        for (i, pair) in levels(spectrum, samples: samples, divisions: divisions).enumerated() {
            let value = amplitude((pair.x + pair.y) * 0.5)
            if radial {
                let angle = start + arc * (Double(i) + 0.5) / divisions
                let thickness = abs(arc) * max(inner, outer / 4) * (1 - spacing) / divisions
                context.saveGState()
                context.translateBy(x: w / 2, y: h / 2)
                context.rotate(by: angle)
                let offset = (outer - inner) * floorLevel
                let length = (outer - inner) * max(0, value - floorLevel)
                context.fill(CGRect(x: shape == .inward ? outer - offset - length : inner + offset, y: -thickness / 2,
                                    width: length, height: thickness))
                context.restoreGState()
            } else {
                let offset = (Double(i) + spacing * 0.5) * pitch
                let thickness = pitch * (1 - spacing)
                // The first frequency band starts at the top of a stack of
                // horizontal bars. Convert its footprint to Core Graphics'
                // bottom origin, retaining a clipped final fractional bar.
                let side = horizontal ? h - offset - thickness : offset
                func draw(_ start: Double, _ end: Double, tip: Double) {
                    guard end > start, thickness > 0 else { return }
                    let edges = horizontal
                        ? CGRect(x: start * w, y: side, width: w * (end - start), height: thickness)
                        : CGRect(x: side, y: start * h, width: thickness, height: h * (end - start))
                    guard softness != nil else { context.fill(edges); return }
                    // Approximate the two independent smooth edges by averaging
                    // coverage at four subpixel footprints. Keep the base fixed.
                    context.saveGState()
                    context.setBlendMode(.plusLighter)
                    context.setAlpha(0.25)
                    for step in [-0.6, -0.2, 0.2, 0.6] {
                        let shift = tip * tipBlur * step * (horizontal ? w : h)
                        let gap = gapBlur * step
                        var area = edges.insetBy(dx: horizontal ? 0 : gap, dy: horizontal ? gap : 0)
                        if horizontal {
                            if tip < 0 { area.origin.x -= shift }
                            area.size.width += shift
                        } else {
                            if tip < 0 { area.origin.y -= shift }
                            area.size.height += shift
                        }
                        if area.size.width > 0 && area.size.height > 0 { context.fill(area) }
                    }
                    context.restoreGState()
                }
                switch shape {
                case .top, .right:
                    draw(1 - value, 1 - floorLevel, tip: -1)
                case .centeredHorizontal, .centeredVertical:
                    // Horizontal channels grow left/right from the center.
                    // For a vertical bar the left channel grows upward.
                    let a = amplitude(horizontal ? pair.x : pair.y)
                    let b = amplitude(horizontal ? pair.y : pair.x)
                    draw(0.5 - 0.5 * a, 0.5 - 0.5 * floorLevel, tip: -1)
                    draw(0.5 + 0.5 * floorLevel, 0.5 + 0.5 * b, tip: 1)
                case .stereoHorizontal, .stereoVertical:
                    let a = amplitude(horizontal ? pair.x : pair.y)
                    let b = amplitude(horizontal ? pair.y : pair.x)
                    draw(0.5 * floorLevel, 0.5 * a, tip: 1)
                    draw(1 - 0.5 * b, 1 - 0.5 * floorLevel, tip: -1)
                default:
                    draw(floorLevel, value, tip: 1)
                }
            }
        }
        guard let image = context.makeImage() else { throw SceneDrawingError.budget("spectrum image") }
        let placement = CGAffineTransform(translationX: rect.minX, y: rect.minY)
            .scaledBy(x: rect.width / w, y: rect.height / h)
        let bars = CIImage(cgImage: image).transformed(by: placement).cropped(to: rect)
        guard intersect && !implicitBackdrop else { return bars }
        return bars.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: input])
    }
}
