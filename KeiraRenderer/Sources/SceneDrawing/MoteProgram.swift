// SPDX-License-Identifier: MIT

/// A soft, additive sprite whose red channel selects between two project
/// colors. The renderer supplies the implementation and the scene supplies
/// only the palette, a depth mode and one texture.
struct MoteProgram {
    let first: Vector
    let second: Vector
    let worldBlur: Bool

    static let digest = "e2cdc9ee7c386be9afd3711239b6e246d8c7b55f53079471415783f58346bf1f"

    static func material(_ pass: Object, resources: SceneResources, bindings: Bindings) throws -> Material {
        try pass.rejectActive(["bind", "target", "command", "vertexshader"])
        guard let textures = pass["textures"] as? [String], textures.count == 1,
              try pass.text("blending", default: "normal").lowercased() == "additive",
              let options = pass["combos"] as? Object,
              options.keys.allSatisfy({ ["USERCOLORBLEND", "WORLDBLUR"].contains($0) }),
              try bindings.scalar(options, "USERCOLORBLEND") == 1 else {
            throw SceneDrawingError.unsupported("particle palette layout")
        }
        let mode = try bindings.scalar(options, "WORLDBLUR")
        let parameters = try MaterialStep.parameters(pass, bindings: bindings)
        guard mode == 0 || mode == 1, parameters.keys.allSatisfy({ ["color1", "color2"].contains($0) }) else {
            throw SceneDrawingError.unsupported("particle palette controls")
        }
        var result = try Material(texture: resources.image(textures[0]), blend: Blend("additive"))
        result.mote = try MoteProgram(first: bindings.vector(parameters, "color1", .white),
                                      second: bindings.vector(parameters, "color2", .white),
                                      worldBlur: mode == 1)
        // Use the same quad footprint as the standard particle pipeline.
        result.spriteScale = 0.5
        return result
    }
}
