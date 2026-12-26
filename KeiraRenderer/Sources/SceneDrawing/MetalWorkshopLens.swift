// SPDX-License-Identifier: MIT
import CoreImage

enum MetalWorkshopLens {
    static let fields: Set<String> = [
        "center", "zoom", "general", "distorsion1", "distorsion2", "chromaticaberration", "focuslength"
    ]

    static let source = """
    float4 workshopLens(texture2d<float> image, float2 uv, float2 extent, constant float4 *u) {
        constexpr sampler edge(coord::normalized, address::clamp_to_edge, filter::linear);
        // Spherical lenses use equal pixel units along both axes. Anamorphic
        // lenses follow the layer's aspect. Authored coordinates point down.
        float2 scale = float2(u[2].w != 0 ? extent.x / extent.y : 1, -1) * 2;
        float2 ray = (uv - 0.5f) * scale * u[1].z;
        float r2 = dot(ray, ray);
        float radial = 1 + r2 * (u[2].x + r2 * u[2].y);
        float2 offset = u[1].yx;
        float2 tangent = sqrt(r2) * offset + 2 * dot(ray, offset) * ray;
        float2 focal = ray / u[1].w;
        float2 point = 0.5f + (focal * radial + tangent) / scale;
        float4 color = image.sample(edge, point);
        if (u[2].z != 0) {
            float2 spread = focal * (r2 * u[2].z) / scale;
            float4 red = image.sample(edge, point + spread);
            float4 blue = image.sample(edge, point - spread);
            // Preserve center-sample coverage across transparent edges.
            color.r = red.r * color.a / max(red.a, 1e-6f);
            color.b = blue.b * color.a / max(blue.a, 1e-6f);
        }
        return color;
    }
    """
}

extension SurfaceRenderer {
    func workshopLens(_ input: CIImage, frame f: WorkshopFrame, flags: [String: Double],
                      mask: Texture?) throws -> CIImage {
        let strength = f.factor("general")
        let zoom = f.scalar("zoom", 1).clamped(to: 0.5...1.5)
        let k1 = f.scalar("distorsion1").clamped(to: -1...1)
        let k2 = f.scalar("distorsion2").clamped(to: -1...1)
        let dispersion = f.scalar("chromaticaberration").clamped(to: -1...1)
        let center = f.values["center"] ?? Vector(0.5, 0.5, 0, 0)
        let focus = f.scalar("focuslength", 1).clamped(to: 0.01...3)
        guard focus != 1 || (strength > 0 && (zoom != 1 || k1 != 0 || k2 != 0 || dispersion != 0
                                             || center.x != 0.5 || center.y != 0.5)) else { return input }
        var u = [SIMD4<Float>](repeating: .zero, count: 12)
        u[0] = SIMD4(41, mask != nil && flags["INVERT"] == 1 ? 1 : 0, 0, mask == nil ? 0 : 1)
        u[1] = SIMD4(Float((0.5 - center.x.clamped(to: 0...1)) * strength),
                     Float((0.5 - center.y.clamped(to: 0...1)) * strength),
                     Float(1 + strength * (1 - zoom)), Float(focus))
        u[2] = SIMD4(Float(k1 * strength), Float(k2 * strength), Float(0.1 * dispersion * strength),
                     flags["TYPE"] == 1 ? 0 : 1)
        let output = try apply([input, mask?.frame(at: f.time), nil, nil], uniforms: u,
                               immutableMaps: mask?.isAnimated == false ? 1 : 0,
                               normalizedMaps: mask?.normalizedArtwork == true ? 1 : 0)
        if output.extent == input.extent { return output }
        let origin = input.extent.integral.origin
        return output.transformed(by: CGAffineTransform(translationX: origin.x, y: origin.y)).cropped(to: input.extent)
    }
}
