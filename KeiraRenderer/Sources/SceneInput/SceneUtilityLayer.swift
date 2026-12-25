// SPDX-License-Identifier: MIT

import Foundation

/// Express the built-in canvas, fill and instance operations in the same
/// declarative format as an authored layer. Keeping the model and its pass
/// separate lets an archive replace either one without replacing the other.
enum SceneUtilityLayer {
    static func descriptor(for key: String) throws -> Data? {
        let canvas = "_rt_FullFrameBuffer"
        let testsDepth = key.hasSuffix("_depthtest.json")
        func layer(_ material: String, flag: String? = nil) -> [String: Any] {
            var model: [String: Any] = ["material": "materials/util/" + material + ".json"]
            if let flag { model[flag] = true }
            // Empty pass-through layers can act as mesh pivots without splitting a depth pass.
            if material.hasPrefix("composelayer") || material == "fullscreenlayer" { model["passthrough"] = true }
            return model
        }
        func pass(_ operation: String, _ inputs: [String?] = []) -> [String: Any] {
            var stage: [String: Any] = [
                "shader": operation,
                "depthtest": testsDepth ? "enabled" : "disabled",
                "depthwrite": "disabled"
            ]
            if !inputs.isEmpty { stage["textures"] = inputs }
            return ["passes": [stage]]
        }

        let descriptor: [String: Any]
        switch key {
        case "models/util/projectlayer.json", "models/util/composelayer.json":
            descriptor = layer("composelayer")
        case "models/util/composelayer_depthtest.json":
            descriptor = layer("composelayer_depthtest")
        case "models/util/fullscreenlayer.json":
            descriptor = layer("fullscreenlayer", flag: "fullscreen")
        case "models/util/solidlayer.json":
            descriptor = layer("solidlayer", flag: "solidlayer")
        case "models/util/solidlayer_depthtest.json":
            descriptor = layer("solidlayer_depthtest", flag: "solidlayer")

        case "materials/util/composelayer.json", "materials/util/composelayer_depthtest.json":
            descriptor = pass("composelayer", [canvas])
        case "materials/util/fullscreenlayer.json":
            descriptor = pass("passthrough", [canvas])
        case "materials/util/solidlayer.json", "materials/util/solidlayer_depthtest.json":
            descriptor = pass("flat")
        case "materials/util/solidlayer_instance.json":
            descriptor = pass("genericimage2", ["util/white"])
        case "materials/util/solidlayer_instance_4.json":
            descriptor = pass("genericimage4", ["util/white"])
        case "materials/util/effectcomposebackground.json":
            descriptor = pass("effectcomposebackground", [nil, canvas])
        default:
            return nil
        }
        return try JSONSerialization.data(withJSONObject: descriptor, options: [.sortedKeys])
    }
}
