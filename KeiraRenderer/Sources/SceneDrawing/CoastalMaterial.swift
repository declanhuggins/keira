// SPDX-License-Identifier: MIT

import CoreImage
import CryptoKit

/// Fixed local approximations for the coastal material set. No controller,
/// vertex program or fragment source from the archive is executed.
enum CoastalMaterial {
    // This controller embeds its entire rig and a long sampled timeline in
    // the source. Recognize the exact data, discard it before interpretation
    // and keep all dependent properties on the same saved pose.
    static func useSavedPose(_ root: inout Object) -> Bool {
        guard var layers = root["objects"] as? [Object], (1...SceneOptions.objectLimit).contains(layers.count),
              let binding = layers[0]["visible"] as? Object, binding.count == 2,
              let visible = binding["value"] as? Bool, let source = binding["script"] as? String,
              source.utf8.count == 149_527,
              SHA256.hash(data: Data(source.utf8)).map({ String(format: "%02x", $0) }).joined() ==
                "df00490b9fe2da4f00063600d0d23b1ff61b7fd1e059cf930d8c15343a804b18"
        else { return false }
        layers[0]["visible"] = visible
        root["objects"] = layers
        return true
    }

    private static let layouts: [String: (digest: String, slots: Int)] = [
        "effects/cloud": ("32706410a5f13fc6837113e437284b9e6d2828cfe30a6699e4521cbd6257ca06", 2),
        "effects/tide": ("be7767e0b3aabf4e93e8ead3e24858d0c1be0591f2293596f5d051e343028bc5", 4),
        "effects/rainpool": ("266e902af17536b63f7f98e12b9678d5e08d037a3b8b9933dfda984a9d2e5f29", 4),
        "effects/silk": ("bd8d99b12e8864514c29df627590b61834b8313d587a6b7604abf64ee6dd40dc", 1),
        "effects/canopy": ("d3f0aac6f9c38f73cb0a4f26157b2576a8d65c1c78438dfc9509a46a94becc37", 1),
        "effects/lens": ("db6d6d7d430fc8cde78d599586935c6c76e90d4182b8b098f5373c9a1c79ceed", 5),
        "effects/clock": ("874887d4e73c4df45a3fb22252e96e2a9664371fbce69abcfefe6aa1ab751faa", 1),
        "effects/drip": ("25cd665c5bdd2b784409d580bfeb6e1d48834384ff36fff3ba371a191bbce888", 1)
    ]

    static func resolve(_ shader: String, passes: [Object], resources: SceneResources,
                        bindings: Bindings) throws -> Material? {
        guard let layout = layouts[shader], passes.count == 1, let pass = passes.first,
              try MeshProgram.pair(shader, resources: resources) == layout.digest else { return nil }
        guard Set(pass.keys) == ["shader", "textures", "combos", "blending", "depthtest", "depthwrite", "cullmode"],
              (pass["combos"] as? Object)?.isEmpty == true, pass["blending"] as? String == "translucent",
              pass["depthtest"] as? String == "disabled", pass["depthwrite"] as? String == "disabled",
              pass["cullmode"] as? String == "nocull", let paths = pass["textures"] as? [String],
              paths.count == layout.slots, paths.allSatisfy({ !$0.isEmpty && !$0.lowercased().hasPrefix("_rt_") })
        else { throw SceneDrawingError.invalid("coastal material") }

        let images = try paths.map { try resources.image($0) }
        let base = images[0]
        var material = Material(texture: base)
        // These layers use RGB for phase, wind and lighting, not a tint.
        material.usesLayerColor = false
        func level(_ name: String) throws -> Double {
            try bindings.scalar(bindings.properties, name, 100).clamped(to: 0...200) / 100
        }
        switch shader {
        case "effects/cloud", "effects/tide", "effects/rainpool":
            let mode: ImageMotion.Mode = shader == "effects/cloud" ? .cloud : shader == "effects/tide" ? .tide : .pool
            let amount = try level(mode == .cloud ? "sky" : mode == .tide ? "waves" : "rain") * level("motion")
            let settings: Object = ["speed": try level("speed") / 32, "amount": amount]
            let motion = try ImageMotion(mode, settings: settings, bindings: bindings, base: base)
            var sources = [Int: Texture]()
            for index in images.indices.dropFirst() { sources[index] = images[index] }
            material.programs = [try MaterialStep(motion: motion, textures: sources, resources: resources)]
        case "effects/lens":
            material = Material(texture: Texture(try eye(images.map(\.first))))
            material.usesLayerColor = false
        case "effects/clock":
            guard base.first.extent.size == CGSize(width: 1344, height: 240) else {
                throw SceneDrawingError.invalid("digit atlas")
            }
            material.alpha = try bindings.scalar(bindings.properties, "clock") == 0 ? 0 : level("clockface")
            material.programs = [MaterialStep(coastalClock: bindings.clock)]
        case "effects/drip":
            material.alpha = try level("glass")
            material.programs = [MaterialStep(coastalRain: try level("speed") / 32)]
        default: break // Cloth and canopy keep their original mesh and artwork.
        }
        return material
    }

    // Two small beads collect on the glass and then fall. Positions
    // here are local to the exported layer, with Core Image's Y axis.
    static func droplets(phase: Double) throws -> CIImage {
        let bounds = CGRect(x: 0, y: 0, width: 418, height: 536)
        var result = CIImage(color: .clear).cropped(to: bounds)
        for (x, y, delay) in [(330.0, 289.0, 0.3), (233.0, 316.0, 0.745)] {
            let age = phase + delay - floor(phase + delay)
            let fill = ((age - 0.303) / 0.067).clamped(to: 0...1)
            let fall = ((age - 0.37) * 66).clamped(to: 0...1)
            guard fill > 0, fall < 1 else { continue }
            let center = CIVector(x: x - 6 * fall, y: y - 3 * fill - 264 * fall * fall)
            let opacity = fill * min(1, (1 - fall) * 4)
            guard let drop = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": center, "inputRadius0": 0, "inputRadius1": 1 + 2.5 * fill,
                "inputColor0": CIColor(red: 0.75, green: 0.93, blue: 1, alpha: 0.78 * opacity),
                "inputColor1": CIColor.clear
            ])?.outputImage else { throw SceneDrawingError.unsupported("radial gradient") }
            result = drop.cropped(to: bounds).composited(over: result)
        }
        return result
    }

    static func eye(_ images: [CIImage]) throws -> CIImage {
        guard images.count == 5 else { throw SceneDrawingError.invalid("eye samplers") }
        let rect = images[0].extent
        let near = rect.width == 312
        let size = near ? CGSize(width: 300, height: 270) : CGSize(width: 240, height: 264)
        guard rect.height == 144, near || rect.width == 168, images[4].extent == rect,
              images[1...3].allSatisfy({ $0.extent.size == size }) else {
            throw SceneDrawingError.invalid("eye texture layout")
        }
        // Convert from the original centered eye region to the local white
        // texture. Source-atop retains the exact coverage of the eyelid.
        let target = near ? CGRect(x: -52, y: -57, width: 400, height: 270)
                          : CGRect(x: -84, y: -81, width: 320, height: 264)
        var result = images[0]
        for i in 1...4 {
            let layer = i == 4 ? images[i] : images[i].transformed(by:
                CGAffineTransform(translationX: target.minX, y: target.minY)
                    .scaledBy(x: target.width / size.width, y: target.height / size.height))
            result = layer.applyingFilter("CISourceAtopCompositing", parameters: [kCIInputBackgroundImageKey: result])
                .cropped(to: rect)
        }
        return result
    }

    static func clock(_ atlas: CIImage, fraction: Double) -> CIImage {
        let minutes = Int(fraction * 1440) % 1440
        let digits = [minutes / 600, minutes / 60 % 10, minutes % 60 / 10, minutes % 10]
        let bounds = CGRect(x: 0, y: 0, width: 362, height: 168)
        var image = CIImage(color: .clear).cropped(to: bounds)
        for (digit, x) in zip(digits, [63.0, 129, 233, 299]) {
            let slice = CGRect(x: digit * 128, y: 0, width: 128, height: 240)
            let transform = CGAffineTransform(translationX: x - 36, y: 24)
                .scaledBy(x: 72.0 / 128, y: 134.0 / 240).translatedBy(x: -slice.minX, y: 0)
            image = atlas.cropped(to: slice).transformed(by: transform).composited(over: image)
        }
        for y in [77, 103] {
            image = CIImage(color: .white).cropped(to: CGRect(x: 178, y: y, width: 6, height: 6)).composited(over: image)
        }
        return image.cropped(to: bounds)
    }
}
