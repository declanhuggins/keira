// SPDX-License-Identifier: MIT

import CoreImage

/// A bounded local visualization of stereo bands supplied by the host. No
/// capture or input source is opened by an effect. Rasterize one small bitmap
/// rather than building a deep tree of per-bar Core Image compositions.
struct WorkshopAudioBars {
    private enum Shape: Int {
        case bottom, top, left, right, inward, outward, centeredHorizontal, centeredVertical, stereoHorizontal, stereoVertical
    }

    private let color, opacity, count, spacing, bounds, gain, radius, angles: Track
    private let shape: Shape
    private let intersect: Bool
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
    }

    /// Keep the peak in each channel before converting to a display layout.
    /// Integrate fractional bins so a tone straddling a bar boundary contributes
    /// to both bars even for counts such as 35 bars from 16 frequency bands.
    private func levels(_ spectrum: [Float], samples: Int) -> [SIMD2<Double>] {
        let group = 64 / resolution
        var bands = [SIMD2<Double>](repeating: .zero, count: resolution)
        for index in 0..<64 {
            let band = index / group
            bands[band].x = max(bands[band].x, min(1, Double(spectrum[index])))
            bands[band].y = max(bands[band].y, min(1, Double(spectrum[64 + index])))
        }
        return (0..<samples).map { i in
            // Use integer units of 1 / samples to avoid rounding at the last bin.
            let start = i * resolution, end = start + resolution
            var value = SIMD2<Double>.zero
            for j in (start / samples)...((end - 1) / samples) {
                let overlap = min(end, (j + 1) * samples) - max(start, j * samples)
                value += bands[j] * Double(overlap)
            }
            return value / Double(resolution)
        }
    }

    func apply(to input: CIImage, time: Double, spectrum: [Float], implicitBackdrop: Bool = false) throws -> CIImage {
        let rect = input.extent
        guard (1...16384).contains(rect.width), (1...16384).contains(rect.height),
              rect.width * rect.height <= 16_777_216, rect.minX.isFinite, rect.minY.isFinite else {
            throw SceneDrawingError.budget("spectrum dimensions")
        }
        let clear = CIImage(color: .clear).cropped(to: rect)
        guard !spectrum.isEmpty else { return clear }
        guard spectrum.count == 128, spectrum.allSatisfy(\.isFinite) else {
            throw SceneDrawingError.invalid("spectrum samples")
        }
        let tint = color.at(time)
        let alpha = opacity.at(time).x.clamped(to: 0...1)
        guard alpha > 0 else { return clear }
        let samples = Int(count.at(time).x.clamped(to: 1...128).rounded())
        let spacing = spacing.at(time).x.clamped(to: 0...1)
        let volume = gain.at(time).x.clamped(to: 0...32)
        let range = bounds.at(time)
        let low = range.x.clamped(to: 0...1), high = range.y.clamped(to: 0...1)
        let radial = shape == .inward || shape == .outward
        let horizontal = [.left, .right, .centeredHorizontal, .stereoHorizontal].contains(shape)
        let width = min(horizontal ? 256 : 512, max(64, Int(rect.width.rounded(.up))))
        let height = min(radial || horizontal ? 512 : 256, max(64, Int(rect.height.rounded(.up))))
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
        let pitch = (horizontal ? h : w) / Double(samples)
        func amplitude(_ input: Double) -> Double {
            low + (high - low) * (input * volume).clamped(to: 0...1)
        }
        for (i, pair) in levels(spectrum, samples: samples).enumerated() {
            let value = amplitude((pair.x + pair.y) * 0.5)
            if radial {
                let angle = start + arc * (Double(i) + 0.5) / Double(samples)
                let thickness = abs(arc) * max(inner, outer / 4) * (1 - spacing) / Double(samples)
                context.saveGState()
                context.translateBy(x: w / 2, y: h / 2)
                context.rotate(by: angle)
                let length = (outer - inner) * value
                context.fill(CGRect(x: shape == .inward ? outer - length : inner, y: -thickness / 2,
                                    width: length, height: thickness))
                context.restoreGState()
            } else {
                let start: Double, end: Double
                switch shape {
                case .top, .right:
                    start = 1 - value
                    end = 1
                case .centeredHorizontal, .centeredVertical:
                    start = (1 - value) / 2
                    end = (1 + value) / 2
                case .stereoHorizontal, .stereoVertical:
                    start = (1 - amplitude(pair.x)) / 2
                    end = (1 + amplitude(pair.y)) / 2
                default:
                    start = 0
                    end = value
                }
                let side = (Double(i) + spacing * 0.5) * pitch, thickness = pitch * (1 - spacing)
                context.fill(horizontal
                    ? CGRect(x: start * w, y: side, width: w * (end - start), height: thickness)
                    : CGRect(x: side, y: start * h, width: thickness, height: h * (end - start)))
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
