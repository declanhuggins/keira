// SPDX-License-Identifier: MIT

import CoreGraphics
import simd

/// Project the simulated center with the model camera. The quad faces the
/// camera, so its pixel size depends on view distance, not its world normal.
struct WorldParticleProjection {
    private let clip: simd_float4x4
    private let halfSize: SIMD2<Double>
    private let pixelsPerUnit: SIMD2<Double>
    private var z: Double
    private var zScale: Double

    init(clip: simd_float4x4, size: CGSize, z: Double, zScale: Double) {
        self.clip = clip
        self.z = z
        self.zScale = zScale
        halfSize = SIMD2(size.width * 0.5, size.height * 0.5)
        let (x, y, zAxis, _) = clip.columns
        let gain = SIMD2(Double(simd_length(SIMD3(x.x, y.x, zAxis.x))),
                         Double(simd_length(SIMD3(x.y, y.y, zAxis.y))))
        pixelsPerUnit = halfSize * gain
    }

    func child(offset: Double, scale: Double) -> Self {
        var result = self
        result.z += offset * zScale
        result.zScale *= scale
        return result
    }

    /// Divide by W only inside the Metal depth interval. Offscreen centers
    /// can still contribute when part of a large sprite overlaps the frame.
    func billboard(at point: Vector, velocity: Vector?, transform: CGAffineTransform)
        -> (placement: CGAffineTransform, velocity: CGPoint)? {
        let xy = CGPoint(x: point.x, y: point.y).applying(transform)
        let depth = z + point.z * zScale
        guard abs(depth) < 16_777_216, abs(xy.x) < 16_777_216, abs(xy.y) < 16_777_216 else { return nil }
        let projected = clip * SIMD4(Float(xy.x), Float(xy.y), Float(depth), 1)
        guard projected.w > 1e-6, projected.w.isFinite, projected.z >= 0, projected.z <= projected.w else { return nil }
        let w = Double(projected.w)
        let ndc = SIMD2(Double(projected.x), Double(projected.y)) / w
        let center = (SIMD2(ndc.x, -ndc.y) + 1) * halfSize
        let axes = SIMD2<Double>(hypot(transform.a, transform.b), hypot(transform.c, transform.d))
        let scale = pixelsPerUnit * axes / w
        guard abs(center.x) < 16_777_216, abs(center.y) < 16_777_216,
              scale.x > 0, scale.y > 0, scale.x < 16_777_216, scale.y < 16_777_216 else { return nil }
        let matrix = CGAffineTransform(a: scale.x, b: 0, c: 0, d: scale.y, tx: center.x, ty: center.y)
        guard let velocity else { return (matrix, .zero) }
        // Differentiate the perspective divide. Even a purely Z-axis
        // velocity can sweep a trail across the image away from the center.
        let delta = CGSize(width: velocity.x, height: velocity.y).applying(transform)
        let tangent = clip * SIMD4(Float(delta.width), Float(delta.height), Float(velocity.z * zScale), 0)
        let dv = SIMD2(Double(tangent.x), Double(tangent.y)) - ndc * Double(tangent.w)
        let local = dv * halfSize / w / scale
        guard local.x.isFinite, local.y.isFinite else { return nil }
        return (matrix, CGPoint(x: local.x, y: -local.y))
    }
}
