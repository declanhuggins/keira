// SPDX-License-Identifier: MIT

import CoreImage

extension WorkshopFilter {
    func composite(_ input: CIImage, frame f: WorkshopFrame, canvas: CIImage) throws -> CIImage {
        guard !canvas.extent.isInfinite, !canvas.extent.isEmpty else {
            throw SceneDrawingError.invalid("background blend")
        }
        if kind == .clippingmask {
            return input.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: f.fit(canvas)])
        }
        let offset = f.values["blendoffset"] ?? .zero
        let zoom = f.scalar("blendscale", 1).clamped(to: 0.01...64)
        let transform = CGAffineTransform(translationX: f.rect.midX + offset.x.clamped(to: -16384...16384),
                                           y: f.rect.midY - offset.y.clamped(to: -16384...16384))
            .rotated(by: -f.scalar("blendangle")).scaledBy(x: zoom, y: zoom)
            .translatedBy(x: -f.rect.midX, y: -f.rect.midY)
        let layer = f.fit(canvas).clampedToExtent().transformed(by: transform).cropped(to: f.rect)
        let mode = flags["BLENDMODE"] == 9 ? "CIOverlayBlendMode" : "CISourceOverCompositing"
        let mixed = layer.applyingFilter(mode, parameters: [kCIInputBackgroundImageKey: input])
        return f.mix(mixed, over: input, amount: f.factor("multiply"))
    }

    func sway(_ input: CIImage, _ f: WorkshopFrame) -> CIImage {
        let b = f.rect, weights = f.values["cornerweights"] ?? Vector(1,1,0,0)
        let direction = f.values["directionweights"] ?? Vector(1,0,0,0)
        let phase = f.scalar("phase") + f.time * f.scalar("speed", 1)
        let distance = f.scalar("strength").clamped(to: -512...512) * sin(phase)
        let power = f.scalar("power", 1).clamped(to: 0.05...8)
        func corner(_ x: CGFloat, _ y: CGFloat, _ strength: Double) -> CIVector {
            let shift = distance * pow(strength.clamped(to: 0...1), power)
            let dx = (shift * direction.x).clamped(to: -b.width * 0.2...b.width * 0.2)
            let dy = (shift * direction.y).clamped(to: -b.height * 0.2...b.height * 0.2)
            return CIVector(x: x + dx, y: y - dy)
        }
        return input.applyingFilter("CIPerspectiveTransform", parameters: [
            "inputTopLeft": corner(b.minX, b.maxY, weights.x), "inputTopRight": corner(b.maxX, b.maxY, weights.y),
            "inputBottomLeft": corner(b.minX, b.minY, weights.z), "inputBottomRight": corner(b.maxX, b.minY, weights.w)
        ])
    }

    func shape(_ input: CIImage, _ f: WorkshopFrame) throws -> CIImage {
        let rect = f.rect, position = f.values["position"] ?? .zero, size = f.values["size"] ?? .white
        let square = flags["B_SQUARE"] == 1
        let unit = min(rect.width, rect.height)
        let w = (square ? unit : rect.width) * size.x.clamped(to: 0.01...4)
        let h = (square ? unit : rect.height) * size.y.clamped(to: 0.01...4)
        let center = CGPoint(x: rect.midX + rect.width * position.x.clamped(to: -2...2),
                             y: rect.midY - rect.height * position.y.clamped(to: -2...2))
        let box = CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
        let transform = CGAffineTransform(translationX: center.x, y: center.y)
            .rotated(by: -f.scalar("rotation")).translatedBy(x: -center.x, y: -center.y)
        let curvature = kind == .roundedmask ? f.factor("radius") : f.factor("notchsize")
        let radius = min(w, h) * 0.5 * curvature
        func mask(_ inset: Double) throws -> CIImage {
            let frame = box.insetBy(dx: inset, dy: inset)
            guard !frame.isEmpty, let matte = CIFilter(name: "CIRoundedRectangleGenerator", parameters: [
                "inputExtent": CIVector(cgRect: frame), kCIInputRadiusKey: max(0, radius - inset),
                "inputColor": CIColor.white
            ])?.outputImage else { throw SceneDrawingError.invalid("rounded mask") }
            let softness = flags["SOFT"] == 0 ? 0 : f.scalar("softness").clamped(to: 0...64)
            let segment = matte.transformed(by: transform)
            let coverage = softness == 0 ? segment : segment.applyingGaussianBlur(sigma: softness)
            return coverage.composited(over: CIImage(color: .black)).cropped(to: rect)
        }
        let outer = try mask(0)
        let result: CIImage
        if kind == .roundedmask {
            result = f.mix(input, over: CIImage(color: .clear), mask: outer)
        } else {
            let thickness = min(w, h) * f.scalar("thickness", 0.05).clamped(to: 0.001...0.49)
            let inner = try mask(thickness)
            func color(_ name: String, _ alpha: String) -> CIImage {
                let pair = f.values[alpha] ?? Vector(0,1,0,0)
                let overlay = CIImage(color: f.color(name, alpha: pair.x)).cropped(to: rect)
                return overlay.composited(over: input.tint(.white, alpha: pair.y.clamped(to: 0...1)))
            }
            let body = f.mix(color("incolor", "insidealpha"), over: color("framecolor", "framealpha"), mask: inner)
            result = f.mix(body, over: color("outcolor", "outalpha"), mask: outer)
        }
        return f.mix(result, over: input, amount: f.factor("opacity"))
    }
}
