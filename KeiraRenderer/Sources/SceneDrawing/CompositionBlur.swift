// SPDX-License-Identifier: MIT
import CoreImage

/// The four-pass Blur uses a reduced surface even when scale is zero.
/// Blur (Precise) has two full-size passes and a different mask slot.
struct CompositionBlur {
    private let renderer: SurfaceRenderer
    private let horizontal, vertical, color, opacity, offset: Track
    private let composite, blend: Int
    private let alpha: Bool
    private let radius: Int
    private let mask: Texture?
    private let contrast: Track?
    private let greyscale: Bool

    var isStatic: Bool {
        mask?.isAnimated != true && contrast?.isConstant != false &&
            [horizontal, vertical, color, opacity, offset].allSatisfy(\.isConstant)
    }

    init(_ passes: [Object], bindings: Bindings, resources: SceneResources, layerID: Int? = nil,
         localContrast: Bool = false) throws {
        guard passes.count == 4 else { throw SceneDrawingError.invalid("blur pass count") }
        for pass in passes { try pass.rejectActive(["command", "target", "bind"]) }
        let first = passes[0]["constantshadervalues"] as? Object ?? [:]
        let x = passes[1]["constantshadervalues"] as? Object ?? (localContrast ? first : [:])
        let y = passes[2]["constantshadervalues"] as? Object ?? x
        let output = passes[3]["constantshadervalues"] as? Object ?? [:]
        let flags = passes[3]["combos"] as? Object ?? [:]
        let taps = passes[1]["combos"] as? Object ?? [:]
        let kernel = try bindings.scalar(taps, "KERNEL", 13)
        // Editor selectors 0, 1 and 2 denote 13, 7 and 3 taps. Some
        // resolved materials store the tap count itself.
        radius = kernel == 3 || kernel == 2 ? 1 :
            kernel == 7 || kernel == 1 ? 3 : 6
        contrast = localContrast ? try bindings.track(output["strength"] == nil ? first : output, "strength", .white) : nil
        greyscale = try localContrast && bindings.scalar(flags, "GREYSCALE") != 0
        horizontal = try bindings.track(x, "scale", .white, count: 2)
        vertical = try bindings.track(y, "scale", .white, count: 2)
        color = try bindings.track(output, "compositecolor", .white, count: 3)
        opacity = try bindings.track(output, "compositealpha", .white)
        offset = try bindings.track(output, "compositeoffset", .zero, count: 2)
        guard let mode = Int(exactly: try bindings.scalar(flags, "COMPOSITE")), (0...3).contains(mode),
              let equation = Int(exactly: try bindings.scalar(flags, "BLENDMODE")), (0...32).contains(equation)
        else { throw SceneDrawingError.invalid("blur blend mode") }
        composite = mode
        blend = equation
        alpha = try bindings.scalar(flags, "BLURALPHA", 1) != 0
        var matte: String?
        for (index, pass) in passes.enumerated() {
            guard let textures = (pass.present("textures") ?? []) as? [Any], textures.count <= 8 else {
                throw SceneDrawingError.invalid("blur textures")
            }
            for (slot, item) in textures.enumerated() {
                if item is NSNull || item as? String == "" { continue }
                if index == 3, slot == 2, LayerEffect.isLocalSampler(item, layerID: layerID) { continue }
                // Resolved Workshop graphs may also carry the same mask in pass zero.
                guard (index == 3 || index == 0), slot == 1, let path = item as? String,
                      !path.lowercased().hasPrefix("_rt_"), matte == nil || matte == path else {
                    throw SceneDrawingError.unsupported("blur mask")
                }
                matte = path
            }
        }
        mask = try bindings.scalar(flags, "ENABLEMASK", 1) != 0 ? matte.map(resources.image) : nil
        renderer = try resources.surfaceRenderer()
    }

    func apply(_ input: CIImage, time: Double, magnification: CGSize) throws -> CIImage {
        var u = [SIMD4<Float>](repeating: .zero, count: 12)
        u[0] = SIMD4(SurfaceRenderer.coarseMode, Float(radius), alpha ? 1 : 0, mask == nil ? 0 : 1)
        // For an enlarged copy of the backdrop, the original layer's texel
        // footprint can span multiple pixels of our fitted canvas.
        // A reduced viewport needs at most one sample for every visible
        // pixel. Do not supersample a copied canvas or expand the budget.
        let mx = Double(magnification.width).clamped(to: 0.25...64)
        let my = Double(magnification.height).clamped(to: 0.25...64)
        u[1] = SIMD4(Float(abs(horizontal.at(time).x).clamped(to: 0...64)),
                     Float(abs(vertical.at(time).y).clamped(to: 0...64)), Float(mx), Float(my))
        let tint = color.at(time), shift = offset.at(time)
        for i in 0..<3 { u[2][i] = Float(tint[i].clamped(to: 0...64)) }
        u[2].w = Float(opacity.at(time).x.clamped(to: 0...1))
        u[3] = SIMD4(Float(composite), Float(blend), Float(shift.x.clamped(to: -16_384...16_384) * mx),
                     Float(-shift.y.clamped(to: -16_384...16_384) * my))
        if let contrast {
            u[10].y = Float(contrast.at(time).x.clamped(to: 0...8))
            u[10].z = greyscale ? 2 : 1
        }
        let sigma: Double
        if contrast != nil {
            sigma = max(0.7, Double(radius + 1) / 3)
        } else {
            // Match the stock kernels by the ratio of the center weight
            // to its first neighbor. The three-tap case is a 1:2:1 filter.
            sigma = switch radius {
            case 1: 1 / sqrt(2 * log(2))
            case 3: 2.021
            default: 7.0 / 3
            }
        }
        var sum: Double = 1
        for i in 1...radius {
            let weight = exp(-Double(i*i)/(2*sigma*sigma))
            u[3+i].x = Float(weight)
            sum += 2 * weight
        }
        u[10].x = Float(1 / sum)
        return try renderer.apply([input, mask?.frame(at: time), nil, nil], uniforms: u,
                                  immutableMaps: mask?.isAnimated == false ? 1 : 0,
                                  normalizedMaps: mask?.normalizedArtwork == true ? 1 : 0)
    }
}
