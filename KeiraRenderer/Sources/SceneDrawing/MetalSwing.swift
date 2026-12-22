// SPDX-License-Identifier: MIT
import CoreImage

enum MetalSwing {
    static let source = """
    float2 swingPosition(float2 uv, float2 extent, float matte, constant float4 *u) {
        // Work in layer heights, with the same downward Y axis as the controls.
        float2 units(extent.x / extent.y, -1);
        float2 start = (u[1].xy - float2(0, 1)) * abs(units);
        float2 span = (u[1].zw - u[1].xy) * abs(units);
        float lengthAxis = length(span);
        if (lengthAxis < 1e-6f) return uv;
        float2 axis = span / lengthAxis;
        float2 normal(-axis.y, axis.x);
        float2 local = uv * units - start;
        float x = dot(local, axis), y = dot(local, normal);
        float motion = u[2].x, edge = u[2].w;
        float along = motion * y * (x - lengthAxis * u[2].y);
        float across = motion * motion * y;
        float side = u[3].x > 0 ? abs(y) : y;
        if (side < 0) return uv;
        float coverage = 1 - smoothstep(u[2].z - edge, u[2].z + edge, side);
        coverage *= smoothstep(-edge, 0.0f, min(x + along, lengthAxis - x - along));
        return uv + (axis * along + normal * across) * (coverage * matte) / units;
    }
    """
}

extension SurfaceRenderer {
    func swing(_ input: CIImage, frame f: WorkshopFrame, flags: [String: Double], mask: Texture?) throws -> CIImage {
        let a = f.values["point0"] ?? Vector(0.25, 0.5, 0, 0)
        let b = f.values["point1"] ?? Vector(0.75, 0.5, 0, 0)
        let amount = f.factor("amount", 0.2)
        let motion = amount * sin(f.time * f.scalar("speed", 2) + 2 * .pi * f.scalar("phase"))
        guard abs(motion) > 1e-7, a != b else { return input }
        var u = [SIMD4<Float>](repeating: .zero, count: 12)
        u[0] = [42, 0, 1, mask == nil ? 0 : 1]
        u[1] = SIMD4<Float>(Vector(a.x, a.y, b.x, b.y))
        u[2] = SIMD4<Float>(Vector(motion, f.factor("center", 0.5), f.factor("size", 0.4) * (1 - abs(motion) * amount / 2),
                                   max(0.00001, f.factor("feather", 0.01))))
        u[3].x = flags["DOUBLESIDED"] == 1 ? 1 : 0
        let result = try apply([input, mask?.frame(at: f.time), nil, nil], uniforms: u,
                               immutableMaps: mask?.isAnimated == false ? 1 : 0,
                               normalizedMaps: mask?.normalizedArtwork == true ? 1 : 0)
        if result.extent == input.extent { return result }
        let origin = input.extent.integral.origin
        return result.transformed(by: CGAffineTransform(translationX: origin.x, y: origin.y)).cropped(to: input.extent)
    }
}
