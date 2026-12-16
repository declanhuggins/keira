// SPDX-License-Identifier: MIT

import CoreImage

/// A bounded local visualization of stereo bands supplied by the host. No
/// capture or input source is opened by an effect. Rasterize one small bitmap
/// rather than building a deep tree of per-bar Core Image compositions.
struct WorkshopAudioBars {
    private let color, opacity, count, spacing, bounds, gain, radius, angles: Track
    private let radial: Bool
    private let resolution: Int

    init(passes: [Object], bindings: Bindings) throws {
        guard passes.count == 1, let values = passes[0]["constantshadervalues"] as? Object,
              let flags = (passes[0].present("combos") ?? Object()) as? Object,
              values.count <= 64, flags.count <= 64 else { throw SceneDrawingError.invalid("spectrum bars") }
        try passes[0].rejectActive(["textures", "command", "target", "bind"])
        let bins = try bindings.scalar(flags, "RESOLUTION", 64)
        guard [16.0, 32.0, 64.0].contains(bins) else { throw SceneDrawingError.invalid("spectrum resolution") }
        resolution = Int(bins)
        let alpha = values["Bar Opacity"] == nil ? "ui_editor_properties_opacity" : "Bar Opacity"
        let limits = values["Bar Bounds"] == nil ? "Lower/Upper Bar Bounds" : "Bar Bounds"
        color = try bindings.track(values, "Bar Color", .white, count: 3)
        opacity = try bindings.track(values, alpha, .white)
        count = try bindings.track(values, "Bar Count", Vector(repeating: Double(resolution)))
        spacing = try bindings.track(values, "Bar Spacing", Vector(repeating: 0.1))
        bounds = try bindings.track(values, limits, Vector(0, 1, 0, 0), count: 2)
        gain = try bindings.track(values, "Volume Factor", .white)
        radius = try bindings.track(values, "Radius", .white)
        angles = try bindings.track(values, "Circle Start/End Angles", Vector(0, 360, 0, 0), count: 2)
        radial = values.present("Circle Start/End Angles") != nil || values.present("Radius") != nil
    }

    func apply(to input: CIImage, time: Double, spectrum: [Float]) throws -> CIImage {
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
        let width = min(512, max(64, Int(rect.width.rounded(.up))))
        let height = min(radial ? 512 : 256, max(64, Int(rect.height.rounded(.up))))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw SceneDrawingError.budget("spectrum pixels")
        }
        let w = Double(width), h = Double(height)
        context.clear(CGRect(x: 0, y: 0, width: w, height: h))
        context.setFillColor(red: tint.x.clamped(to: 0...1), green: tint.y.clamped(to: 0...1),
                             blue: tint.z.clamped(to: 0...1), alpha: alpha)
        let binsPerBand = 64 / resolution
        var bands = [Double](repeating: 0, count: resolution)
        for i in 0..<64 {
            let stereo = (Double(spectrum[i]) + Double(spectrum[64 + i])) * 0.5
            bands[i / binsPerBand] += stereo.clamped(to: 0...1) / Double(binsPerBand)
        }
        let span = angles.at(time)
        let start = span.x.truncatingRemainder(dividingBy: 360) * .pi / 180
        let arc = (span.y - span.x).clamped(to: -360...360) * .pi / 180
        let outer = min(w, h) * 0.5
        let inner = outer * radius.at(time).x.clamped(to: 0...2) * 0.45
        let pitch = w / Double(samples)
        for i in 0..<samples {
            let first = i * resolution / samples
            let last = max(first + 1, (i + 1) * resolution / samples)
            let level = (bands[first..<last].reduce(0, +) / Double(last - first) * volume).clamped(to: 0...1)
            let value = low + (high - low) * level
            if radial {
                let angle = start + arc * (Double(i) + 0.5) / Double(samples)
                let thickness = abs(arc) * max(inner, outer / 4) * (1 - spacing) / Double(samples)
                context.saveGState()
                context.translateBy(x: w / 2, y: h / 2)
                context.rotate(by: angle)
                context.fill(CGRect(x: inner, y: -thickness / 2, width: (outer - inner) * value, height: thickness))
                context.restoreGState()
            } else {
                context.fill(CGRect(x: (Double(i) + spacing * 0.5) * pitch, y: 0,
                                    width: pitch * (1 - spacing), height: h * value))
            }
        }
        guard let image = context.makeImage() else { throw SceneDrawingError.budget("spectrum image") }
        let placement = CGAffineTransform(translationX: rect.minX, y: rect.minY)
            .scaledBy(x: rect.width / w, y: rect.height / h)
        return CIImage(cgImage: image).transformed(by: placement).cropped(to: rect)
    }
}
