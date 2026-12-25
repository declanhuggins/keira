// SPDX-License-Identifier: MIT

import CoreImage
import CryptoKit
import SceneInput

/// Identifies a known input layout by *both* bounded shader files. The only
/// executable code is Keira's fixed Metal library. A renamed, missing or
/// modified pair gets no special privileges based on a material name.
struct MeshProgram {
    let id: Int
    let controls: [Track]
    let testsDepth: Bool
    let writesDepth: Bool
    let cullsBack: Bool
    let reflection: Bool
    var translucent = false

    static func identity(vertex: Data, fragment: Data) -> String {
        var hash = SHA256()
        hash.update(data: vertex)
        hash.update(data: Data([0]))
        hash.update(data: fragment)
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func pair(_ shader: String, resources: SceneResources) throws -> String? {
        var path = shader.hasPrefix("shaders/") ? shader : "shaders/" + shader
        if path.hasSuffix(".frag") { path.removeLast(5) }
        do {
            return try identity(vertex: resources.archive.shaderData(at: path + ".vert"),
                               fragment: resources.archive.shaderData(at: path + ".frag"))
        } catch SceneInputError.missing { return nil }
    }

    static func resolve(_ shader: String, passes: [Object], resources: SceneResources,
                        bindings: Bindings) throws -> Material? {
        guard passes.count == 1, let pass = passes.first else { return nil }
        guard let key = try pair(shader, resources: resources) else { return nil }
        let id: Int
        let parameters: [Track]
        if let layout = VehicleShaders.layouts[key] {
            id = layout
            parameters = try VehicleShaders.controls(id: layout, pass: pass, bindings: bindings)
        } else if let layout = MolecularShaders.layouts[key] {
            id = layout
            parameters = try MolecularShaders.controls(id: layout, pass: pass, bindings: bindings)
        } else if let layout = SynthShaders.layouts[key] {
            id = layout
            parameters = try SynthShaders.controls(id: layout, pass: pass, bindings: bindings)
        } else { return nil }
        try pass.rejectActive(["target", "command", "bind"])
        guard parameters.count <= 12, pass["textures"] == nil || pass["textures"] is [String],
              pass["combos"] == nil || pass["combos"] is Object,
              pass["constantshadervalues"] == nil || pass["constantshadervalues"] is Object else {
            throw SceneDrawingError.invalid("mesh shader inputs")
        }
        let paths = pass["textures"] as? [String] ?? []
        guard paths.count <= 4 else { throw SceneDrawingError.budget("mesh sampler count") }
        let white = Texture(CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1)))
        var reflection = false
        var maps = [Texture]()
        for (slot, name) in paths.enumerated() {
            switch name.lowercased() {
            case "_rt_reflection" where id == 3 && slot == 1:
                reflection = true
                maps.append(Texture(CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))))
            case "_rt_fullframebuffer" where id == 42 && slot == 0:
                // The procedural horizon uses the second sampler exclusively.
                maps.append(white)
            default:
                guard !name.isEmpty, !name.lowercased().hasPrefix("_rt_") else {
                    throw SceneDrawingError.unsupported("model render target")
                }
                let texture = try resources.image(name)
                guard !texture.isAnimated else { throw SceneDrawingError.unsupported("animated mesh sampler") }
                maps.append(texture)
            }
        }
        let program = try renderState(id: id, controls: parameters, pass: pass, reflection: reflection)
        var result = try Material(texture: maps.first ?? white, blend: Blend(pass.text("blending", default: "normal")))
        result.meshProgram = program
        result.unlit = true
        if maps.count > 1 { result.normals = maps[1] }
        if maps.count > 2 { result.emissive = maps[2] }
        if maps.count > 3 { result.mask = maps[3] }
        return result
    }

    static func renderState(id: Int, controls: [Track], pass: Object, reflection: Bool) throws -> MeshProgram {
        func depth(_ name: String, _ alias: String, fallback: Bool = true) throws -> Bool {
            if pass[name] == nil && pass[alias] == nil { return fallback }
            switch try pass.text(pass[name] == nil ? alias : name, default: "enabled").lowercased() {
            case "enabled": return true
            case "disabled": return false
            default: throw SceneDrawingError.unsupported("mesh depth mode")
            }
        }
        let cull = try pass.text("cullmode", default: "normal").lowercased()
        guard cull == "normal" || cull == "nocull" else { throw SceneDrawingError.unsupported("model culling") }
        // Overlapping additive shells accumulate light while still testing
        // against opaque geometry. An explicit depth write takes precedence.
        let blend = try pass.text("blending", default: "normal").lowercased()
        let additive = try Blend(blend).isAdditive
        var program = try MeshProgram(id: id, controls: controls,
                                      testsDepth: depth("depthtest", "depthtesting"),
                                      writesDepth: depth("depthwrite", "depthwriting", fallback: !additive),
                                      cullsBack: cull == "normal", reflection: reflection)
        program.translucent = blend == "translucent"
        return program
    }
}
