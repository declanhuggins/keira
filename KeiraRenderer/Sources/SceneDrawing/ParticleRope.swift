// SPDX-License-Identifier: MIT

import CoreImage

/// A cursor rope has no intrinsic velocity. Reconstruct the emitter position
/// at each birth by interpolating observations on its local clock. Never
/// invent a path before the first observation or across a gap in input.
final class ParticleCursorPath {
    private let offset: Vector
    private var samples = [(time: Double, position: Vector)]()
    private var bounds = CGRect.null

    init(_ system: Object, bindings: Bindings) throws {
        let emitters = try system.objects("emitter", limit: 16)
        let points = try system.objects("controlpoint", limit: 32)
        guard emitters.count == 1, let emitter = emitters.first,
              try bindings.scalar(emitter, "flags") == 2,
              let id = try Int(exactly: bindings.scalar(emitter, "controlpoint")), (0...31).contains(id),
              let point = try points.first(where: { try bindings.scalar($0, "id") == Double(id) }),
              try bindings.scalar(point, "flags") == 1,
              try bindings.scalar(point, "locktopointer", 1) != 0 else {
            throw SceneDrawingError.unsupported("cursor rope binding")
        }
        offset = try bindings.vector(point, "offset")
    }

    func record(_ position: Vector?, at time: Double, lifetime: Double, bounds: CGRect) throws -> Bool {
        guard let position else {
            samples.removeAll(keepingCapacity: true)
            return false
        }
        guard abs(position.x) <= 16_777_216, abs(position.y) <= 16_777_216 else {
            throw SceneDrawingError.budget("cursor rope position")
        }
        if let last = samples.last {
            if time < last.time || time - last.time > lifetime || bounds != self.bounds {
                samples.removeAll(keepingCapacity: true)
            } else if last.time == time {
                samples.removeLast()
            }
        }
        self.bounds = bounds
        if samples.count == 256 { samples.removeFirst() }
        samples.append((time, position + offset))
        return true
    }

    func position(at birth: Double) -> Vector? {
        guard let first = samples.first, birth >= first.time else { return nil }
        var lo = 0, hi = samples.count - 1
        if birth >= samples[hi].time { return samples[hi].position }
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if samples[mid].time <= birth { lo = mid } else { hi = mid }
        }
        let a = samples[lo], b = samples[hi]
        return a.position + (b.position - a.position) * ((birth - a.time) / (b.time - a.time))
    }
}

/// Ropes connect distinct births in emission order. A rope trail samples a
/// single birth's trajectory. Both use the ordinary sprite sink, one bounded
/// quad per segment, with the source image's vertical axis along the curve.
struct ParticleRope {
    struct Knot {
        let position: Vector
        let width: Double
        let tint: Vector
        let alpha: Double
    }

    let steps: Int
    let history: Double?
    let cursor: ParticleCursorPath?

    init(_ item: Object, isTrail: Bool, capacity: Int, bindings: Bindings, system: Object? = nil) throws {
        try item.rejectActive(["uvscale"])
        switch try bindings.scalar(item, "flags") {
        case 0:
            cursor = nil
        case 1 where !isTrail:
            guard let system else { throw SceneDrawingError.unsupported("cursor rope scope") }
            cursor = try ParticleCursorPath(system, bindings: bindings)
        default:
            throw SceneDrawingError.unsupported("rope flags")
        }
        guard let subdivision = try Int(exactly: bindings.scalar(item, "subdivision", 0)),
              let segments = try Int(exactly: bindings.scalar(item, "segments", isTrail ? 4 : 1)),
              (0...128).contains(subdivision), (1...128).contains(segments) else {
            throw SceneDrawingError.invalid("rope resolution")
        }
        // Reduce smoothness before a single renderer can consume the entire
        // scene's geometry limit. Each emitted segment is charged separately.
        let detail = min(32, max(1, 4096 / max(1, capacity)))
        steps = min(detail, segments * max(1, subdivision))
        if isTrail {
            let length = try bindings.scalar(item, "length", 1)
            guard (0...600).contains(length) else { throw SceneDrawingError.invalid("rope trail length") }
            history = length
        } else {
            history = nil
        }
    }

    /// The texture covers the full history. A young particle initially
    /// exposes only the head of the texture. Adjacent sections share a
    /// cross-section, even around a turn and under nonuniform layer scale.
    func drawTrail(_ path: [Vector], firstFraction: Double, width: Double, tint: Vector, alpha: Double,
                   image: CIImage, transform: CGAffineTransform, camera: CGAffineTransform?, blend: Blend,
                   canvas: inout CIImage, batch: SpriteBatch?, sink: ParticleSink?) throws -> Bool {
        guard path.count >= 2, width > 0, alpha > 0 else { return false }
        guard width <= 65_536 else { throw SceneDrawingError.budget("rope width") }
        let projection = camera ?? transform
        let projected = width * sqrt(abs(projection.a * projection.d - projection.b * projection.c))
        guard projected > 0, projected < 16_777_216 else { return false }
        // Give a subpixel stroke a footprint even between pixel centers.
        // Preserve its integrated opacity as the footprint widens.
        let thickness = batch == nil ? projected : max(2, projected)
        let opacity = min(1, alpha * projected / thickness)
        let points = path.map { point -> SIMD2<Double> in
            let p = CGPoint(x: point.x, y: point.y).applying(transform)
            return SIMD2(p.x, p.y)
        }
        func normal(_ index: Int) throws -> SIMD2<Double> {
            let vector = points[index] - points[index - 1]
            let length = hypot(vector.x, vector.y)
            guard length <= 16_777_216 else { throw SceneDrawingError.budget("rope geometry") }
            guard length > 0.0001 else { return .zero }
            return SIMD2(vector.y, -vector.x) / length
        }
        let rect = image.extent
        let source = try batch.map { _ in try SpriteBatch.Source(image, extent: rect, blend: blend) }
        var drew = false
        var direction = try normal(1)
        var edge = direction * thickness
        for i in 1..<points.count {
            let from = points[i - 1], to = points[i]
            let next = i + 1 < points.count ? try normal(i + 1) : direction
            let start = edge
            // Limit the miter near a reversal. A stationary span restarts
            // the strip without introducing a zero-width cap.
            let dot = direction.x * next.x + direction.y * next.y
            edge = (direction + next) * (thickness / max(0.5, 1 + dot))
            defer { direction = next }
            guard direction != .zero else { continue }
            let v1 = 1 - Double(points.count - 1 - i) / Double(steps)
            let v0 = max(0, v1 - (i == 1 ? firstFraction : 1) / Double(steps))
            guard v1 > v0 else { continue }
            if let batch, let source {
                if try batch.appendRibbon(source, from: from, to: to, startEdge: start, endEdge: edge,
                                          range: Float(v0)...Float(v1), tint: tint, opacity: opacity) {
                    drew = true
                }
            } else {
                // The diagnostic sink accepts affine pieces. Supply just the
                // matching slice of the source, preserving its image origin.
                let crop = CGRect(x: rect.minX, y: rect.minY + rect.height * v0,
                                  width: rect.width, height: rect.height * (v1 - v0))
                let slice = image.cropped(to: crop)
                let delta = to - from
                let axis = direction * thickness / crop.width
                let placement = CGAffineTransform(a: axis.x, b: axis.y, c: delta.x / crop.height,
                                                   d: delta.y / crop.height, tx: from.x, ty: from.y)
                    .translatedBy(x: -crop.midX, y: -crop.minY)
                let bounds = crop.applying(placement)
                guard bounds.intersects(canvas.extent) else { continue }
                guard bounds.width <= 16_777_216, bounds.height <= 16_777_216 else {
                    throw SceneDrawingError.budget("rope coverage")
                }
                if let sink {
                    try sink(slice, placement, tint, opacity, blend)
                } else {
                    let piece = slice.tint(tint, alpha: opacity)
                        .placed(by: placement, croppedTo: canvas.extent.intersection(bounds.integral))
                    canvas = blend.composite(piece, over: canvas).cropped(to: canvas.extent)
                }
                drew = true
            }
        }
        return drew
    }

    func draw(_ knots: [Knot], image: CIImage, transform: CGAffineTransform,
              blend: Blend, canvas: inout CIImage, sink: ParticleSink?) throws -> Bool {
        guard knots.count >= 2 else { return false }
        let output = canvas.extent
        var drew = false
        let slices = steps
        for index in 1..<knots.count {
            let a = knots[index - 1], b = knots[index]
            let incoming = (b.position - knots[max(0, index - 2)].position) * 0.5
            let outgoing = (knots[min(index + 1, knots.count - 1)].position - a.position) * 0.5
            var previous = a.position
            for slice in 1...slices {
                let t = Double(slice) / Double(slices)
                let point: Vector
                if slice == slices {
                    point = b.position
                } else {
                    // Cubic Hermite interpolation with shared endpoint tangents.
                    let s = 1 - t
                    let chord = a.position + (b.position - a.position) * (t * t * (3 - 2 * t))
                    point = chord + (incoming * s - outgoing * t) * (s * t)
                }
                let from = previous
                previous = point
                let mix = t - 0.5 / Double(slices)
                let opacity = a.alpha + (b.alpha - a.alpha) * mix
                let width = a.width + (b.width - a.width) * mix
                let delta = point - from
                let length = hypot(delta.x, delta.y)
                guard opacity > 0, width > 0, length > 0.0001 else { continue }
                guard length <= 16_777_216, width <= 65_536 else { throw SceneDrawingError.budget("rope geometry") }
                let placement = transform.translatedBy(x: (from.x + point.x) / 2, y: (from.y + point.y) / 2)
                    .rotated(by: atan2(-delta.x, delta.y))
                    .scaledBy(x: width / image.extent.width, y: length / image.extent.height)
                    .translatedBy(x: -image.extent.midX, y: -image.extent.midY)
                let bounds = image.extent.applying(placement)
                guard bounds.intersects(output) else { continue }
                guard bounds.width <= 16_777_216, bounds.height <= 16_777_216 else {
                    throw SceneDrawingError.budget("rope coverage")
                }
                let tint = a.tint + (b.tint - a.tint) * mix
                if let sink {
                    try sink(image, placement, tint, opacity, blend)
                } else {
                    let piece = image.tint(tint, alpha: opacity)
                        .placed(by: placement, croppedTo: output.intersection(bounds.integral))
                    canvas = blend.composite(piece, over: canvas).cropped(to: output)
                }
                drew = true
            }
        }
        return drew
    }
}

/// Map successive births onto a line or circle in the emitter's local plane.
struct ParticleSequence {
    private struct Point {
        let offset: Vector
        let tracksCursor: Bool
        init(id: Int, points: [Object], bindings: Bindings) throws {
            let point = try points.first { try bindings.scalar($0, "id") == Double(id) }
            guard id == 0 || point != nil else { throw SceneDrawingError.invalid("sequence control point") }
            let values = point ?? [:]
            offset = try bindings.vector(values, "offset")
            guard let flags = try Int(exactly: bindings.scalar(values, "flags")), (0...3).contains(flags) else {
                throw SceneDrawingError.invalid("sequence point flags")
            }
            tracksCursor = try bindings.scalar(values, "locktopointer", Double(flags & 1)) != 0
        }
        func position(_ cursor: Vector?) -> Vector { offset + (tracksCursor ? cursor ?? .zero : .zero) }
    }

    private let start: Point
    private let end: Point?
    private let count: Int
    private let mirror: Bool
    private let bounds: Vector
    private let lowSpeed: Vector
    private let highSpeed: Vector

    init(_ item: Object, circle: Bool, system: Object, bindings: Bindings) throws {
        let samples = try bindings.scalar(item, "count", 2)
        let behavior = try item.text("limitbehavior", default: "repeat").lowercased()
        bounds = try bindings.vector(item, "bounds", Vector(0, 1, 0, 0))
        guard ["repeat", "mirror"].contains(behavior), (2...65536).contains(samples),
              (0...1).contains(bounds.x), (bounds.x...1).contains(bounds.y) else {
            throw SceneDrawingError.invalid("particle sequence")
        }
        count = Int(samples.rounded())
        mirror = behavior == "mirror"
        let points = try system.objects("controlpoint", limit: 32)
        guard let first = try Int(exactly: bindings.scalar(item, circle ? "controlpoint" : "controlpointstart")),
              let last = try Int(exactly: bindings.scalar(item, "controlpointend", 1)),
              (0...31).contains(first), (0...31).contains(last) else {
            throw SceneDrawingError.invalid("sequence control point")
        }
        start = try Point(id: first, points: points, bindings: bindings)
        end = try circle ? nil : Point(id: last, points: points, bindings: bindings)
        lowSpeed = try bindings.vector(item, "speedmin")
        highSpeed = try bindings.vector(item, "speedmax", lowSpeed)
    }

    func apply(birth: Int, pointer: Vector?, position: inout Vector, random: inout ParticleRandom) -> Vector {
        let period = end == nil ? count : count - 1
        let index = mirror ? period - abs(birth % (2 * period) - period) : birth % count
        let ratio = bounds.x + (bounds.y - bounds.x) * Double(index) / Double(period)
        let anchor = start.position(pointer)
        if let end {
            position += anchor + (end.position(pointer) - anchor) * ratio
            return .zero
        }
        let angle = ratio * 2 * .pi
        let normal = Vector(cos(angle), sin(angle), 0, 0)
        let tangent = Vector(-normal.y, normal.x, 0, 0)
        position = anchor + normal * hypot(position.x, position.y)
        let speed = lowSpeed + (highSpeed - lowSpeed) * random.next()
        return tangent * speed.x + normal * speed.y
    }
}
