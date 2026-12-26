// SPDX-License-Identifier: MIT

import Foundation

/// A copy is a bounded image descriptor, never an arbitrary script object.
/// Only a counted initializer may allocate, with one allocation per iteration.
struct ScriptLayerCopies {
    let name: String?
    let count: Int

    struct Allocation {
        let source: String
        let template: Int?
        let indices: Range<Int>
    }

    static func validate(_ setup: SceneScriptProgram.Handler?, operations: Int) throws -> Self? {
        guard operations == 1, let setup else { return nil }
        let invalid = SceneDrawingError.unsupported("dynamic SceneScript copies")
        var source: String?
        var body = setup.body
        if case .recoveringLayer(let actions, _)? = body.last {
            guard body.count == 2, case .declare(let local, nil, _) = body[0], actions.count == 4,
                  case .assign(let target, nil, "=", .call(.variable("thisScene")?, .getLayer, let args)) = actions[0],
                  target == local, args.count == 1, case .literal(.text(let name)) = args[0], !name.isEmpty,
                  case .branch(.binary("==", .variable(let tested), .literal(.undefined)), let yes, let no) = actions[1],
                  tested == local, no.isEmpty, yes.count == 1, case .result(nil) = yes[0],
                  case .assign(let original, "visible", "=", .literal(.boolean(false))) = actions[3],
                  original == local else { throw invalid }
            source = name
            body = [actions[2]]
        }
        guard case .countedLoop(let counter, _, .literal(.number(let first)),
                                .binary("<", .variable(let key), .literal(.number(let end))), 1, let loop)? = body.last,
              key == counter, first == 0 || first == 1, let count = Int(exactly: end - first),
              (1...64).contains(count), case .declare(let handle,
                    .call(.variable("thisScene")?, .createLayer, let args)?, let kind)? = loop.first,
              args.count == 1, kind != .function, handle != counter,
              body.dropLast().allSatisfy({ if case .assign(_, nil, "=", .member(.variable("thisLayer"), _)) = $0 {
                  return true
              }; return false }) else { throw invalid }
        if source == nil {
            guard case .variable("thisLayer") = args[0] else { throw invalid }
        } else {
            guard case .call(.variable("thisScene")?, .getInitialLayerConfig, let inputs) = args[0],
                  inputs.count == 1, case .variable(let original) = inputs[0],
                  case .declare(let local, nil, _) = setup.body[0], original == local else { throw invalid }
        }
        for action in loop.dropFirst() {
            switch action {
            case .assign(let item, let field?, "=", _) where item == handle &&
                ["origin", "scale", "angles", "alpha", "color", "visible"].contains(field): continue
            case .assign(_, nil, "=", .member(.variable(let item), _)) where item == handle: continue
            case .appendNumber(_, .variable(let item)) where item == handle: continue
            default: throw invalid
            }
        }
        return Self(name: source, count: count)
    }
}

extension SceneScripts {
    func appendCopies(_ objects: inout [Object]) throws {
        let originals = objects
        for (owner, object) in originals.enumerated() {
            let effects = object["effects"] as? [Object] ?? []
            for candidate in [object] + effects {
                guard let visible = candidate["visible"] as? Object, let source = visible["script"] as? String,
                      source.contains("createLayer"), let plan = try SceneScriptProgram(source).layerCopies else { continue }
                let template: Int?
                if let name = plan.name { template = originals.firstIndex { $0["name"] as? String == name } }
                else { template = owner }
                let start = objects.count
                if let template {
                    var item = originals[template]
                    guard item["image"] is String, item["sound"] == nil, item["particle"] == nil,
                          item["light"] == nil, item["text"] == nil else {
                        throw SceneDrawingError.unsupported("non-image SceneScript copy")
                    }
                    item.removeValue(forKey: "id")
                    item.removeValue(forKey: "name")
                    if template == owner {
                        guard candidate["image"] != nil else { throw SceneDrawingError.unsupported("recursive copy") }
                        item["visible"] = visible["value"] ?? true
                    }
                    var bytes = 0, scripts = 0
                    try Self.visitScripts(item) { script in
                        guard !script.contains("createLayer") else { throw SceneDrawingError.unsupported("recursive copy") }
                        bytes += script.utf8.count
                        scripts += 1
                    }
                    guard objects.count + plan.count <= SceneOptions.objectLimit,
                          bytes * plan.count <= 131072, scripts * plan.count <= 64 else {
                        throw SceneDrawingError.budget("generated images")
                    }
                    objects.append(contentsOf: repeatElement(item, count: plan.count))
                }
                guard copies[owner] == nil else { throw SceneDrawingError.unsupported("multiple copy initializers") }
                copies[owner] = .init(source: source, template: template, indices: start..<objects.count)
            }
        }
        if !copies.isEmpty {
            var bytes = 0, count = 0
            Self.visitScripts(objects) { bytes += $0.utf8.count; count += 1 }
            guard bytes <= 131072, count <= 64 else { throw SceneDrawingError.budget("SceneScript document") }
        }
    }
}
