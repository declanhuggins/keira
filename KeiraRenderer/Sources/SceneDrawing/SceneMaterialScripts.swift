// SPDX-License-Identifier: MIT

import Foundation

struct ScriptMaterialKey: Hashable {
    let path: String
    let field: String
}

/// Retain only the first pass's image color and opacity bindings. All
/// other reads of the asset continue to see its validated saved values.
struct ScriptMaterialInput {
    let key: ScriptMaterialKey
    let name: String
    let source: String
    let binding: Object

    static func inputs(_ data: Data, path: String) throws -> [Self] {
        let raw = try document(data, limit: 1_048_576, sceneScriptEnabled: true)
        guard let passes = raw["passes"] as? [Object], let pass = passes.first,
              let fields = pass["constantshadervalues"] as? Object else { return [] }
        let shader = try pass.text("shader", default: "genericimage2").lowercased()
        let scrolling = shader.hasPrefix("workshop/") && shader.hasSuffix("/custom_tint")
        let image = ["genericimage", "genericimage2", "genericimage3", "genericimage4", "image"].contains(shader)
        guard scrolling || image else { return [] }
        if shader == "genericimage", fields.keys.contains(where: {
            ["bright", "power", "scroll 1 x", "scroll 1 y"].contains($0.lowercased())
        }) { return [] }
        var result = [Self]()
        for name in fields.keys.sorted() {
            let field = name.lowercased()
            guard field == "color" || field == "alpha", let binding = fields[name] as? Object,
                  let source = binding["script"] as? String, !source.isEmpty else { continue }
            result.append(Self(key: .init(path: path, field: field), name: name, source: source, binding: binding))
        }
        return result
    }
}
