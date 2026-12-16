// SPDX-License-Identifier: MIT

import CoreImage

/// The built-in single-emitter, dye-enabled fluid layout. Metadata names
/// are the only link to an authored effect. The simulation stages, buffers
/// and all GPU instructions are owned by the renderer.
final class FluidEffect {
    static let path = "effects/fluidsimulation/effect.json"
    static let passCount = 18

    let mask: CIImage
    let color: CIImage
    let uniforms: [SIMD4<Float>]
    private var solver: FluidEffectSolver?

    init(_ effect: Object, passes: [Object], resources: SceneResources) throws {
        let unsupported = SceneDrawingError.unsupported("fluid simulation layout")
        guard try effect.text("file").lowercased() == Self.path,
              Set(effect.keys).isSubset(of: ["file", "id", "name", "passes", "visible"]),
              passes.count == Self.passCount else { throw unsupported }
        let common: Set<String> = ["emitterAngle0", "emitterPos0", "emitterSpeed0"]
        let layouts: [Int: Set<String>] = [
            1: common.union(["curl", "cursorinfluence", "emitterSize0"]),
            3: common.union(["pressure"]),
            14: common.union(["dissipation", "forcedirection", "forcestrength", "lifetime", "viscosityfactor"]),
            15: common.union(["dissipation", "dissipationfactor", "emitterSize0", "lifetime"]),
            16: common.union(["depth"]),
            17: common.union(["brightness", "feather", "hue", "opacity"])
        ]
        var fields = [Int: Object]()
        for (index, pass) in passes.enumerated() {
            var allowed: Set<String> = ["id"]
            if let layout = layouts[index] {
                allowed.insert("constantshadervalues")
                guard let values = pass["constantshadervalues"] as? Object, Set(values.keys) == layout else {
                    throw unsupported
                }
                fields[index] = values
            }
            if index == 14 || index == 17 { allowed.insert("textures") }
            if index == 15 {
                allowed.insert("combos")
                guard let combos = pass["combos"] as? Object, Set(combos.keys) == ["DYE"],
                      try number(combos["DYE"], field: "fluid dye", default: 0) == 1 else { throw unsupported }
            }
            guard Set(pass.keys).isSubset(of: allowed) else { throw unsupported }
        }

        func value(_ slot: Int, _ key: String, _ range: ClosedRange<Double>) throws -> Double {
            guard let field = fields[slot]?.present(key) else { throw unsupported }
            let x = try number(field, field: key, default: 0)
            guard range.contains(x) else { throw SceneDrawingError.invalid("fluid \(key)") }
            return x
        }
        func emitter(_ slot: Int) throws -> SIMD4<Double> {
            guard let raw = fields[slot]?["emitterPos0"] as? String, raw.utf8.count <= 64,
                  raw.split(whereSeparator: { $0.isWhitespace }).count == 2 else { throw unsupported }
            let point = try components(raw, field: "fluid emitter", default: .zero, count: 2)
            guard (0...1).contains(point.x), (0...1).contains(point.y) else {
                throw SceneDrawingError.invalid("fluid emitter position")
            }
            return try SIMD4(point.x, point.y, value(slot, "emitterAngle0", -64...64),
                             value(slot, "emitterSpeed0", 0...512))
        }
        let jet = try emitter(1)
        let dye = try emitter(15)
        // The exporter repeats the dye emitter in pressure, advection and
        // display records. Reject independently varying emitters here.
        for slot in [3, 14, 16, 17] {
            guard try emitter(slot) == dye else { throw unsupported }
        }
        let force = try value(14, "forcestrength", -512...512)
        let angle = try value(14, "forcedirection", -64...64)
        let sizes = try SIMD4(value(1, "emitterSize0", 0.0001...1), value(15, "emitterSize0", 0.0001...1),
                              value(1, "curl", 0...128), value(3, "pressure", 0...1))
        let velocity = try SIMD4(force * cos(angle), force * sin(angle), value(14, "viscosityfactor", 0...1),
                                 value(1, "cursorinfluence", 0...8))
        let loss = try SIMD4(value(14, "dissipation", 0...32), value(15, "dissipation", 0...32),
                             value(15, "dissipationfactor", 0...64), value(16, "depth", 0...16))
        let decay = try SIMD4(value(14, "lifetime", 0.001...600), value(15, "lifetime", 0.001...600),
                              value(17, "brightness", 0...16), value(17, "feather", 0.01...16))
        let paint = try SIMD4(value(17, "hue", 0...1), value(17, "opacity", 0...1), 0, 0)
        uniforms = [jet, dye, sizes, velocity, loss, decay, paint].map { SIMD4<Float>($0) }

        func image(_ index: Int) throws -> CIImage {
            guard let slots = passes[index]["textures"] as? [Any], slots.count == 4,
                  slots.prefix(3).allSatisfy({ $0 is NSNull }), let name = slots.last as? String,
                  !name.isEmpty, !name.lowercased().hasPrefix("_rt_") else { throw unsupported }
            let texture = try resources.image(name)
            let size = texture.first.extent
            guard !texture.isAnimated, size.origin == .zero, size == size.integral,
                  (1...256).contains(size.width), (1...256).contains(size.height) else {
                throw SceneDrawingError.unsupported("fluid sampler")
            }
            return texture.first
        }
        mask = try image(14)
        color = try image(17)
    }

    func apply(to image: CIImage, time: Double, pointer: CGPoint) throws -> CIImage {
        if solver == nil { solver = try FluidEffectSolver(mask: mask, color: color) }
        guard let solver else { throw SceneDrawingError.invalid("fluid renderer") }
        do {
            return try solver.apply(to: image, time: time, pointer: pointer, settings: uniforms)
        } catch {
            self.solver = nil
            throw error
        }
    }
}
