// SPDX-License-Identifier: MIT

import CoreGraphics

/// Scripts hold only an index into the graph's bounded layer list. Reads
/// resolve tracks at frame time and never call another layer's evaluator.
struct ScriptLayer {
    let name: String
    let parent: Int?
    let origin: Track?
    let scale: Track
    let angles: Track
    let size: CGSize
    let visible: Track
    let alpha: Track
    let color: Track
    var id: String?
    var angleScale = 1.0
    var frameEnds: [Double] = []

    func value(_ field: String, frame: ScriptFrame) throws -> ScriptValue {
        func sample(_ track: Track) -> Vector { track.scriptSample(at: frame.time, rewind: frame.rewind) }
        switch field {
        case "name":
            guard name.utf8.count <= 4096 else { throw SceneDrawingError.budget("SceneScript text") }
            return .text(name)
        case "origin": return .vector(origin.map(sample) ?? .zero, 3)
        case "scale": return .vector(sample(scale), 3)
        case "angles": return .vector(sample(angles) * angleScale, 3)
        case "size": return .size(size)
        case "visible": return .boolean(sample(visible).x != 0)
        case "alpha": return .number(sample(alpha).x)
        case "color": return .vector(sample(color), 3)
        default: throw SceneDrawingError.unsupported("SceneScript layer property")
        }
    }
}

struct ScriptLayers {
    private let layers: [ScriptLayer]
    private var names = [String: Int]()
    private var ids = [String: Int]()

    init(_ layers: [ScriptLayer] = []) {
        self.layers = layers
        for (index, layer) in layers.enumerated() {
            if !layer.name.isEmpty, layer.name.utf8.count <= 4096, names[layer.name] == nil {
                names[layer.name] = index
            }
            if let id = layer.id { ids[id] = index }
        }
    }

    subscript(_ index: Int) -> ScriptLayer? { layers.indices.contains(index) ? layers[index] : nil }

    func matchesLayout(of old: ScriptLayers) -> Bool {
        layers.count == old.layers.count && zip(layers, old.layers).allSatisfy {
            $0.id == $1.id && $0.name == $1.name && $0.parent == $1.parent && $0.frameEnds == $1.frameEnds
        }
    }

    func reference(_ index: Int?) -> ScriptValue {
        guard let index, layers.indices.contains(index) else { return .undefined }
        return .layer(index)
    }

    func query(_ method: SceneScriptProgram.Method, _ args: [ScriptValue]) throws -> ScriptValue {
        if method == .getLayerCount, args.isEmpty { return .number(Double(layers.count)) }
        guard args.count == 1 else { throw ScriptValue.invalid }
        switch (method, args[0]) {
        case (.getLayer, .text(let name)): return reference(names[name] ?? ids[name])
        case (.getLayer, .number(let index)): return reference(Int(exactly: index))
        case (.getLayerByID, .text(let id)): return reference(ids[id])
        default: throw ScriptValue.invalid
        }
    }
}
