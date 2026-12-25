// SPDX-License-Identifier: MIT

import CoreImage

extension WorkshopFilter {
    /// Animated thread bundles and optional audio-modulated single curves
    /// share one small raster. Work is capped at 256 paths of 97 points.
    func waves(_ input: CIImage, _ f: WorkshopFrame, audio: Double) throws -> CIImage {
        let width = Int(Double(f.rect.width).clamped(to: 64...512))
        let height = Int(Double(f.rect.height).clamped(to: 64...256))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw SceneDrawingError.budget("ribbon pixels")
        }
        let w = Double(width), h = Double(height)
        let bundle = kind == .wavegfx
        let count = bundle ? Int(f.scalar("numberofribbons", 1).clamped(to: 1...256)) : 1
        let turn = 2 * Double.pi
        let phase = turn * f.time / f.scalar("waveperiod", 1).clamped(to: 0.1...10_000)
        let twist = turn * f.time / f.scalar("twistperiod", 1).clamped(to: 0.1...10_000)
        let frequency = f.scalar("frequency", 0.1).clamped(to: -2...2) * 10
        let movement = turn * f.time * f.scalar("speed", 1).clamped(to: -100...100)
        let gain = (f.scalar("amplitude", 1) * f.scalar("intensity", 0.1) * (1 + audio)).clamped(to: -2...2)
        let offset = f.values["offset"] ?? .zero
        let shift = offset.x.clamped(to: -10...10)
        let baseline = 0.5 - (offset.y / f.rect.height).clamped(to: -2...2)
        let color = f.values["color"] ?? .white
        let opacity = bundle ? min(1, 12 / Double(count)) : f.factor("opacity")
        context.clear(CGRect(x: 0, y: 0, width: w, height: h))
        context.setLineWidth(f.scalar("wavethickness", 1).clamped(to: 0.5...16))
        context.setStrokeColor(red: color.x.clamped(to: 0...1), green: color.y.clamped(to: 0...1),
                               blue: color.z.clamped(to: 0...1), alpha: opacity)
        for thread in 0..<count {
            let v = Double(thread) / Double(max(1, count - 1)) - 0.5
            context.beginPath()
            for i in 0...96 {
                let x = Double(i) / 96
                let y: Double
                if bundle {
                    let center = 0.5 + 0.22 * sin(turn * x + phase + v * 0.7)
                    y = center + v * 0.42 * cos(turn * 1.5 * x + twist)
                } else {
                    y = baseline + gain * sin(turn * frequency * (x - shift) + movement)
                }
                let point = CGPoint(x: x * w, y: y * h)
                if i == 0 { context.move(to: point) } else { context.addLine(to: point) }
            }
            context.strokePath()
        }
        guard let bitmap = context.makeImage() else { throw SceneDrawingError.budget("ribbon image") }
        let trace = f.fit(CIImage(cgImage: bitmap))
        if bundle {
            return input.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: trace])
        }
        return trace.composited(over: input)
    }

    /// Draw a bounded trace from the same 64 stereo frequency bins as the
    /// bars. The host does not expose PCM or grant this effect capture access.
    func trace(_ input: CIImage, _ f: WorkshopFrame, spectrum: [Float]) throws -> CIImage {
        guard !spectrum.isEmpty else { return input }
        guard spectrum.count == 128, spectrum.allSatisfy(\.isFinite) else {
            throw SceneDrawingError.invalid("spectrum trace")
        }
        let last = Int(f.scalar("frequencymax", 63).clamped(to: 1...63))
        let exponent = f.scalar("audioexponent", 1).clamped(to: 0.05...8)
        let bands = (0...last).map {
            let value = (Double(spectrum[$0]) + Double(spectrum[64 + $0])) / 2
            return pow(value.clamped(to: 0...1), exponent)
        }
        guard bands.contains(where: { $0 > 0 }) else { return input }
        let width = Int(Double(f.rect.width).clamped(to: 64...512))
        let height = Int(Double(f.rect.height).clamped(to: 64...256))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw SceneDrawingError.budget("waveform pixels")
        }
        let w = Double(width), h = Double(height)
        context.clear(CGRect(x: 0, y: 0, width: w, height: h))
        let oscilloscope = kind == .audioresponsiveoscilloscope
        let baseline = ((oscilloscope ? 0.5 : 0) + f.scalar("offset")).clamped(to: -1...2)
        let gain = (f.scalar("scale", 1) * (oscilloscope ? 0.1 : 1)).clamped(to: 0...4)
        let phase = f.time * f.scalar("flow", 1).clamped(to: -128...128)
        let cycles = f.scalar("scope", 2).clamped(to: 0...16)
        let smoothing = f.factor("wavesmoothness", 0)
        let trace = CGMutablePath()
        for i in 0...128 {
            let x = Double(i) / 128
            let frequency = x * Double(last)
            let low = Int(frequency), high = min(last, low + 1)
            var value = bands[low] + (bands[high] - bands[low]) * (frequency - Double(low))
            let average = (bands[max(0, low - 1)] + bands[low] + bands[high]) / 3
            value += (average - value) * smoothing
            if oscilloscope {
                value *= sin(x * cycles * 2 * .pi + phase)
            } else {
                let peak = pow(1 - abs(2 * x - 1), f.scalar("peakpower", 1).clamped(to: 0.1...16))
                value *= 1 + peak * f.factor("peaks", 0)
            }
            let point = CGPoint(x: w * x, y: h * (baseline + value * gain))
            if i == 0 { trace.move(to: point) } else { trace.addLine(to: point) }
        }
        let opacity = f.factor("opacity"), tint = (f.values["color"] ?? .white) * f.scalar("brightness", 1)
        let thickness = f.scalar("wavethickness", 0.5) * (oscilloscope ? 4 : h)
        context.setLineWidth(thickness.clamped(to: 1...16))
        context.setLineJoin(.round)
        context.setStrokeColor(red: tint.x.clamped(to: 0...1), green: tint.y.clamped(to: 0...1),
                               blue: tint.z.clamped(to: 0...1), alpha: opacity)
        context.addPath(trace)
        context.strokePath()
        if let fill = f.values["fillcolor"] {
            trace.addLine(to: CGPoint(x: w, y: h * baseline))
            trace.addLine(to: CGPoint(x: 0, y: h * baseline))
            trace.closeSubpath()
            context.setFillColor(red: fill.x.clamped(to: 0...1), green: fill.y.clamped(to: 0...1),
                                 blue: fill.z.clamped(to: 0...1), alpha: opacity * 0.5)
            context.addPath(trace)
            context.fillPath()
        }
        guard let bitmap = context.makeImage() else { throw SceneDrawingError.budget("waveform image") }
        let waveform = f.fit(CIImage(cgImage: bitmap))
        if oscilloscope, flags["TRANSPARENCY"] != 1 {
            // The default pass writes color, preserving the source matte.
            return waveform.applyingFilter("CISourceAtopCompositing",
                parameters: [kCIInputBackgroundImageKey: input]).cropped(to: f.rect)
        }
        return waveform.composited(over: input)
    }

    /// Four fixed octaves bound the work independently of the authored count.
    /// Evaluate the field on a small surface, then project it onto the layer.
    func turbulence(_ input: CIImage, _ f: WorkshopFrame, reference: CIImage?) throws -> CIImage {
        guard let noise else { throw SceneDrawingError.invalid("noise texture") }
        let side = 256.0
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        let divisions = Int(f.scalar("fractals", 3).clamped(to: 1...4))
        let gain = f.factor("fractalinfluence", 0.5)
        let base = f.scalar("fractalscaling", 2).clamped(to: 1...4)
        let offset = f.values["offset"] ?? .zero, scale = f.values["scale"] ?? .white
        let angle = f.scalar("scrollirection")
        let phase = f.scalar("scrollspeed") * f.time
        let x = offset.x + phase * cos(angle), y = offset.y - phase * sin(angle)
        let z = f.scalar("animationspeed") * f.time + f.scalar("seed")
        var image = CIImage(color: .black).cropped(to: rect)
        var weight = 0.0
        for i in 0..<divisions {
            let level = pow(base, Double(i)), a = pow(gain, Double(i))
            weight += a
            let dx = (x * level + z * Double(i + 1)).truncatingRemainder(dividingBy: 1)
            let dy = (y * level - z * Double(i)).truncatingRemainder(dividingBy: 1)
            let move = CGAffineTransform(translationX: dx * side, y: dy * side)
                .scaledBy(x: 24 / (level * abs(scale.x).clamped(to: 0.1...16)),
                          y: 24 / (level * abs(scale.y).clamped(to: 0.1...16)))
            let tile = noise.applyingFilter("CIAffineTile", parameters: [kCIInputTransformKey: move]).cropped(to: rect)
            let sample = tile.clampedToExtent().applyingGaussianBlur(sigma: 6 / level).cropped(to: rect)
            image = sample.tint(.white * a, alpha: 1).applyingFilter("CIAdditionCompositing", parameters: [
                kCIInputBackgroundImageKey: image
            ])
        }
        let thresholds = f.values["thresholds"] ?? Vector(0,1,0,0)
        let distance = thresholds.y - thresholds.x
        let span = abs(distance) < 0.01 ? 0.01 : distance
        let amplitude = f.values["magnitude"] ?? .white
        let multiplier = ((amplitude.x + amplitude.y) / (2 * weight * span)).clamped(to: -32...32)
        let bias = (-(thresholds.x + f.scalar("thresholdsoffset")) / span).clamped(to: -32...32)
        var field = image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: multiplier, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: multiplier, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: multiplier, w: 0),
            "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0)
        ]).applyingFilter("CIColorClamp").applyingFilter("CIGammaAdjust", parameters: [
            "inputPower": f.scalar("exponent", 1).clamped(to: 0.1...8)
        ])
        if flags["PERSPSWITCH"] == 1 {
            func point(_ index: Int) throws -> CIVector {
                guard let p = f.values["point\(index)"] else { throw SceneDrawingError.invalid("noise projection") }
                return CIVector(x: f.rect.minX + f.rect.width * p.x.clamped(to: -2...3),
                                y: f.rect.maxY - f.rect.height * p.y.clamped(to: -2...3))
            }
            let points = try (0...3).map(point)
            for i in 0..<4 {
                let a = points[i], b = points[(i + 1) % 4], c = points[(i + 2) % 4]
                let cross = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
                guard cross < -0.001 else { throw SceneDrawingError.invalid("noise projection") }
            }
            field = field.applyingFilter("CIPerspectiveTransform", parameters: [
                "inputTopLeft": points[0], "inputTopRight": points[1],
                "inputBottomRight": points[2], "inputBottomLeft": points[3]
            ]).cropped(to: f.rect)
        } else { field = f.fit(field) }
        let low = CIImage(color: f.color("colorlow", .zero))
        let high = CIImage(color: f.color("colorhigh"))
        // The shared image selects the noise tint. It must never replace
        // the backdrop outside the projected noise or at zero opacity.
        let tint = reference.map { f.mix(high, over: low, mask: f.fit($0)) } ?? high
        let colored = f.mix(tint, over: low, mask: field)
        let body = flags["WRITEALPHA"] == 1 ? f.mix(colored, over: CIImage(color: .clear), mask: field) : colored
        return body.tint(.white, alpha: f.factor("opacity")).composited(over: input)
    }
}
