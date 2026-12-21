// SPDX-License-Identifier: MIT

import CoreImage

/// Keep a short history of pointer motion. The renderer uses one serial
/// queue per composition. A seek drops all waves from the previous frame.
final class WorkshopRipple {
    private var events = [(time: Double, point: CGPoint)]()
    private var lastTime = -Double.infinity
    private var lastPoint: CGPoint?

    func apply(_ input: CIImage, frame f: WorkshopFrame, collision: CIImage?) -> CIImage {
        let box = f.rect
        if f.time < lastTime {
            events.removeAll()
            lastPoint = nil
        }
        lastTime = f.time
        let duration = (2 / max(0.25, f.scalar("rippledecay", 1))).clamped(to: 0.25...4)
        events.removeAll { f.time - $0.time > duration }
        if let old = lastPoint {
            if hypot(old.x - f.pointer.x, old.y - f.pointer.y) > 0.002 {
                if events.count == 3 { events.removeFirst() }
                events.append((f.time, f.pointer))
                lastPoint = f.pointer
            }
        } else {
            lastPoint = f.pointer
        }
        guard !events.isEmpty else { return input }
        // White blocks the water simulation. A collision mask is binary,
        // even when the author used a soft brush.
        let obstacle = collision.map { f.fit($0).applyingFilter("CIColorThreshold", parameters: ["inputThreshold": 0.5]) }
        var image = input
        let unit = min(box.width, box.height)
        let width = (f.scalar("ripplescale", 0.25) * unit * 0.2).clamped(to: 1...128)
        // Overlapping rings compound their refraction. Keep small authored
        // strengths gentle when the cursor crosses a high-contrast edge.
        let refraction = 0.5 * pow(f.factor("ripplestrength", 0.25), 3)
        for event in events {
            let seconds = f.time - event.time
            let radius = width + unit * seconds * f.scalar("ripplespeed", 0.3).clamped(to: 0...2)
            let strength = refraction * (1 - seconds / duration)
            let x = box.minX + event.point.x * box.width
            let y = box.minY + event.point.y * box.height
            let wave = image.clampedToExtent().applyingFilter("CITorusLensDistortion", parameters: [
                kCIInputCenterKey: CIVector(x: x, y: y),
                kCIInputRadiusKey: min(radius, 4096), kCIInputWidthKey: width, "inputRefraction": 1 + strength
            ]).cropped(to: box)
            if let obstacle {
                // Reject impulses originating on land without a CPU readback.
                let origin = CGRect(x: min(floor(x), box.maxX - 1), y: min(floor(y), box.maxY - 1), width: 1, height: 1)
                image = f.mix(image, over: wave, mask: obstacle.clamped(to: origin))
            } else {
                image = wave
            }
        }
        guard let obstacle else { return image }
        return f.mix(input, over: image, mask: obstacle)
    }
}

extension WorkshopFilter {
    func warp(_ input: CIImage, frame f: WorkshopFrame, canvas: CIImage, map: CIImage?) throws -> CIImage {
        let b = f.rect, v = f.values
        let w = Double(b.width), h = Double(b.height)
        func shifted(_ x: Double, _ y: Double) -> CIImage {
            input.clampedToExtent().transformed(by: CGAffineTransform(translationX: x * w, y: y * h))
        }
        switch kind {
        case .depthmap:
            guard let map else { throw SceneDrawingError.invalid("depth map") }
            let origin = f.factor("centered", 1) * 0.5
            let x = Double(f.pointer.x) - origin
            let y = 1 - Double(f.pointer.y) - origin
            let invert = f.factor("invert", 0)
            let mid = f.factor("midlevel", 0.5)
            let amount = (f.scalar("strength", 0.1) * min(w, h) * 0.2).clamped(to: -256...256)
            // Interpolate four translated depth planes. A constant map must
            // still move with the pointer, including at pure black or white.
            let field = f.fit(map)
            func plane(_ z: Double) -> CIImage {
                let delta = (invert + (1 - 2 * invert) * z - mid) * amount
                return shifted(x * delta / w, y * delta / h).cropped(to: b)
            }
            var image = plane(0)
            for step in 0..<3 {
                let bias = -Double(step)
                let mask = field.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 3, y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0, y: 3, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: 3, w: 0),
                    "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0)
                ]).applyingFilter("CIColorClamp")
                image = f.mix(plane(Double(step + 1) / 3), over: image, mask: mask)
            }
            return image
        case .transform:
            let offset = v["offset"] ?? .zero, scale = v["scale"] ?? .white
            let sx = scale.x.clamped(to: -32...32), sy = scale.y.clamped(to: -32...32)
            guard abs(sx) >= 0.001, abs(sy) >= 0.001 else { throw SceneDrawingError.invalid("effect scale") }
            let move = CGAffineTransform(translationX: b.midX + offset.x.clamped(to: -8...8) * w,
                                         y: b.midY - offset.y.clamped(to: -8...8) * h)
                .rotated(by: -f.scalar("angle")).scaledBy(x: sx, y: sy).translatedBy(x: -b.midX, y: -b.midY)
            let source = flags["REPEAT"] == 1 ? input.applyingFilter("CIAffineTile") : input
            return source.transformed(by: move)
        case .skew:
            let left = f.scalar("left").clamped(to: -1...1), right = f.scalar("right").clamped(to: -1...1)
            let top = f.scalar("top").clamped(to: -1...1), bottom = f.scalar("bottom").clamped(to: -1...1)
            let x = CGAffineTransform(translationX: b.midX + w * (top + bottom) / 2,
                                      y: b.midY - h * (left + right) / 2)
            let shear = CGAffineTransform(a: 1, b: (left - right) * h / w,
                                          c: (top - bottom) * w / h, d: 1, tx: 0, ty: 0)
            guard abs(shear.a * shear.d - shear.b * shear.c) > 0.01 else {
                throw SceneDrawingError.invalid("skew transform")
            }
            let source = flags["REPEAT"] == 1 ? input.applyingFilter("CIAffineTile") : input
            return source.transformed(by: CGAffineTransform(translationX: -b.midX, y: -b.midY)
                .concatenating(shear).concatenating(x))
        case .irismovement:
            let scale = (v["cursorscale"] ?? .white) * (v["cursorscalemultiplier"] ?? .white)
            let cap = v["cursorscalelimit"] ?? .white
            let dx = abs(cap.x).clamped(to: 0...4), dy = abs(cap.y).clamped(to: 0...4)
            // The signed cursor spans -1...1. A unit of iris travel moves
            // one thousandth of the layer, in the image's own coordinates.
            return shifted(((2 * Double(f.pointer.x) - 1) * scale.x).clamped(to: -dx...dx) * 0.001,
                           ((2 * Double(f.pointer.y) - 1) * scale.y).clamped(to: -dy...dy) * 0.001)
        case .swing:
            let a = v["point0"] ?? .zero, z = v["point1"] ?? Vector(1,0,0,0)
            let pivot = a + (z - a) * f.factor("center", 0.5)
            let x = b.minX + w * pivot.x.clamped(to: -2...3), y = b.maxY - h * pivot.y.clamped(to: -2...3)
            let amplitude = f.scalar("amount", 0.2).clamped(to: -2...2)
            let angle = amplitude * sin(f.time * f.scalar("speed", 1) + f.scalar("phase"))
            let turn = CGAffineTransform(translationX: x, y: y).rotated(by: angle).translatedBy(x: -x, y: -y)
            let length = max(1, f.factor("size", 0.4) * h)
            let feather = f.factor("feather", 0.05) * length
            guard let matte = CIFilter(name: "CILinearGradient", parameters: [
                "inputPoint0": CIVector(x: x, y: y + feather), "inputPoint1": CIVector(x: x, y: y - length),
                "inputColor0": CIColor.black, "inputColor1": CIColor.white
            ])?.outputImage else { throw SceneDrawingError.unsupported("swing gradient") }
            return f.mix(input.clampedToExtent().transformed(by: turn), over: input, mask: matte)
        case .refraction:
            guard let map, canvas.extent.width > 0, canvas.extent.height > 0, !canvas.extent.isInfinite else {
                throw SceneDrawingError.invalid("refraction input")
            }
            let scale = v["scale"] ?? .white
            let texture = f.fit(map).applyingFilter("CIAffineTile", parameters: [
                kCIInputTransformKey: CGAffineTransform(scaleX: 1 / abs(scale.x).clamped(to: 0.05...64),
                                                        y: 1 / abs(scale.y).clamped(to: 0.05...64))
            ])
            let background = input.composited(over: f.fit(canvas)).clampedToExtent()
            return background.applyingFilter("CIDisplacementDistortion", parameters: [
                "inputDisplacementImage": texture, kCIInputScaleKey: (f.scalar("strength", 0.05) * w).clamped(to: -256...256)
            ])
        case .cloudmotion:
            guard let map else { throw SceneDrawingError.invalid("cloud motion") }
            let angle = f.scalar("direction")
            let shift = (f.time * f.scalar("speed", 0.02)).truncatingRemainder(dividingBy: 1)
            let grain = f.scalar("granularity", 1).clamped(to: 0.05...8)
            let width = w / f.scalar("granularityhorizontal", 1).clamped(to: 0.05...8)
            let tile = map.applyingFilter("CIAffineTile", parameters: [
                kCIInputTransformKey: CGAffineTransform(translationX: cos(angle) * shift * width,
                                                        y: sin(angle) * shift * h / grain)
                    .scaledBy(x: width / map.extent.width, y: h / (grain * map.extent.height))
            ])
            let x = cos(angle), y = sin(angle)
            let displacement = tile.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: x, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: y, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: 0.5 * (1 - x), y: 0.5 * (1 - y), z: 0, w: 0)
            ])
            return input.clampedToExtent().applyingFilter("CIDisplacementDistortion", parameters: [
                "inputDisplacementImage": displacement, kCIInputScaleKey: (f.scalar("amount", 0.01) * h).clamped(to: -256...256)
            ])
        case .periodicshake:
            let duration = f.scalar("duration", 1).clamped(to: 0.001...1000)
            let cycle = duration + f.scalar("period", 1).clamped(to: 0...1000)
            let t = abs(f.time * f.scalar("timescale", 1) + f.scalar("offset")).truncatingRemainder(dividingBy: cycle)
            if t >= duration { return input }
            let weight = pow(max(0, sin(.pi * t / duration)), f.scalar("easing", 1).clamped(to: 0.01...10))
            let phase = t * f.scalar("speed", 1) * 2 * .pi
            let friction = v["friction"] ?? .white, bounds = v["bounds"] ?? Vector(-1,1,0,0)
            let amplitude = f.scalar("strength", 0.1).clamped(to: -1...1) * weight * 0.1
            func offset(_ angle: Double, _ axis: Double) -> Double {
                let wave = bounds.x + (bounds.y - bounds.x) * (0.5 + 0.5 * sin(angle))
                return amplitude * wave.clamped(to: -2...2) * axis.clamped(to: -2...2)
            }
            let moved = shifted(offset(phase, friction.x), offset(phase * 1.37, friction.y))
            if let map { return f.mix(moved, over: input, mask: f.fit(map)) }
            return moved
        default: throw SceneDrawingError.invalid("warp type")
        }
    }
}
