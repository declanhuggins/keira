// SPDX-License-Identifier: MIT

import Foundation

/// Fold fixed trigonometry in generated layout expressions. A numeric or
/// Boolean global is eligible only when *every* other occurrence is an
/// unambiguous operand, excluding shadowing, parameters, and mutations.
struct ScriptFixedAngles {
    private var constants = [String: ScriptValue]()

    init?(globals: [SceneScriptProgram.Statement], tokens: [String]) {
        guard !tokens.contains("=>") else { return nil }
        let terms: Set<String> = ["+", "-", "*", "/", "%", "!", "?"]
        var declared = Set<String>()
        var rejected = Set<String>()
        var parameterDepth = 0
        for i in tokens.indices {
            let name = tokens[i]
            let next = i + 1 < tokens.count ? tokens[i + 1] : ""
            if name == "Math" && next != "." { return nil }
            if name == "(", parameterDepth > 0 || (i >= 2 && tokens[i - 2] == "function") {
                parameterDepth += 1
            }
            if parameterDepth > 0 {
                if name == ")" { parameterDepth -= 1 }
                rejected.insert(name)
                continue
            }
            let previous = i > 0 ? tokens[i - 1] : ""
            if ["var", "let", "const"].contains(previous), next == "=", declared.insert(name).inserted { continue }
            if terms.contains(previous) && (terms.contains(next) || [")", ":", ",", ";"].contains(next)) { continue }
            if previous == "(" && terms.contains(next) { continue }
            if previous == "," && next == ")" { continue }
            rejected.insert(name)
        }
        for statement in globals {
            guard case .declare(let name, .literal(let value)?, _) = statement, declared.contains(name),
                  !rejected.contains(name) else { continue }
            switch value {
            case .number, .boolean: constants[name] = value
            default: continue
            }
        }
        if constants.isEmpty { return nil }
    }

    func fold(_ method: SceneScriptProgram.Method, _ arguments: [SceneScriptProgram.Expression]) -> ScriptValue? {
        guard (method == .sin || method == .cos), arguments.count == 1,
              let angle = try? scalar(arguments[0]) else { return nil }
        return try? ScriptValue.math(method, [angle]).checked()
    }

    private func scalar(_ expr: SceneScriptProgram.Expression) throws -> ScriptValue {
        switch expr {
        case .literal(.number(let n)): return .number(n)
        case .variable(let name):
            if let value = constants[name] { return value }
        case .member(.variable("Math"), "PI"): return .number(.pi)
        case .unary("!", let x): return try .boolean(!scalar(x).truthy)
        case .unary("-", let x): return try .number(-scalar(x).scalar())
        case .binary(let op, let x, let y) where ["+", "-", "*", "/", "%"].contains(op):
            return try scalar(x).operation(op, scalar(y)).checked()
        case .conditional(let test, let yes, let no):
            return try scalar(scalar(test).truthy ? yes : no)
        default: break
        }
        throw ScriptValue.invalid
    }
}

/// Resolve only fixed, unconditional allocations before the immutable draw
/// graph is built. Placement and property expressions still run on every
/// applicable script tick with the ordinary shared instruction budget.
struct ScriptLayerPlan {
    let path: String
    let count: Int
    let insertion: String
    let array: String?
    let assignments: [(String, SceneScriptProgram.Expression)]

    // Only expressions invariant across the allocation loop can be
    // evaluated once. Allow no calls except literal vector constructors.
    private static func invariant(_ value: SceneScriptProgram.Expression) -> Bool {
        switch value {
        case .literal, .member(.variable("scriptProperties"), _): return true
        case .call(nil, let method, let arguments) where [.Vec2, .Vec3, .Vec4].contains(method):
            return arguments.allSatisfy {
                if case .literal = $0 { return true }
                return false
            }
        default: return false
        }
    }

    static func validate(_ setup: SceneScriptProgram.Handler?, globals: [SceneScriptProgram.Statement],
                         operations: Int) throws -> Self? {
        guard operations != 0 else { return nil }
        let unsupported = SceneDrawingError.unsupported("dynamic SceneScript layers")
        guard operations == 2, let setup else { throw unsupported }
        var insertion: String?
        var local = setup.function.variables.union(setup.parameters)
        var constants = [String: Double]()
        for case .declare(let name, .literal(.number(let value))?, .constant) in globals {
            constants[name] = value
        }
        for statement in setup.body {
            if case .declare(let name, _, _) = statement { local.insert(name) }
            switch statement {
            case .declare(let name, .call(.variable("thisScene")?, .getLayerIndex, let args)?, _):
                guard args.count == 1, case .variable("thisLayer") = args[0] else { throw unsupported }
                insertion = name
            case .declare, .appendNumber: continue
            case .countedLoop(let counter, _, .literal(.number(1)),
                              .binary("<", .variable(let checked), let bound), 1, let body):
                let end: Double
                switch bound {
                case .literal(.number(let value)): end = value
                case .variable(let name) where name != counter && !local.contains(name):
                    guard let value = constants[name] else { throw unsupported }
                    end = value
                default: throw unsupported
                }
                guard counter == checked, let limit = Int(exactly: end), (2...64).contains(limit),
                      let insertion, insertion != counter,
                      case .declare(let handle, .call(.variable("thisScene")?, .createLayer, let args)?, let kind)? = body.first,
                      kind != .function, Set([insertion, handle, counter]).isDisjoint(with:
                        ["thisLayer", "thisScene", "thisObject", "scriptProperties", "shared"]),
                      handle != counter, handle != insertion, args.count == 1, case .literal(.text(let path)) = args[0],
                      path.hasPrefix("models/"), path.hasSuffix(".json"), !path.contains("\\"),
                      !path.contains("\0"), !path.contains(":"),
                      path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({
                          !$0.isEmpty && $0 != "." && $0 != ".."
                      }) else { throw unsupported }
                var sorted = false
                var array: String?
                var assignments = [(String, SceneScriptProgram.Expression)]()
                for action in body.dropFirst() {
                    switch action {
                    case .invoke(.call(.variable("thisScene")?, .sortLayer, let args)):
                        guard args.count == 2, case .variable(let item) = args[0], item == handle,
                              case .variable(let index) = args[1], index == insertion else { throw unsupported }
                        sorted = true
                    case .assign(let name, let field?, "=", let value) where name == handle && invariant(value):
                        guard ["origin", "scale", "angles", "visible", "alpha", "opacity", "color", "brightness",
                               "parallaxDepth", "alignment"].contains(field) else { throw unsupported }
                        assignments.append((field, value))
                    case .appendNumber(let target, .variable(let name)) where name == handle:
                        guard array == nil, target != counter, target != handle else { throw unsupported }
                        array = target
                    default: throw unsupported
                    }
                }
                guard sorted else { throw unsupported }
                return Self(path: path, count: limit - 1, insertion: insertion, array: array, assignments: assignments)
            default: throw unsupported
            }
        }
        throw unsupported
    }

    func image(in program: SceneScriptProgram, owner: Object) -> String {
        // Workshop imports may rewrite an image resource to a scoped path
        // while leaving the embedded script's relative literal unchanged.
        for statement in program.globals {
            guard case .declare("__workshopId", .literal(.text(let id))?, _) = statement,
                  !id.isEmpty, id.utf8.allSatisfy({ (48...57).contains($0) }) else { continue }
            let imported = "models/workshop/\(id)/\(path.dropFirst("models/".count))"
            if imported == owner["image"] as? String { return imported }
        }
        return path
    }
}

extension SceneScripts {
    func expandingLayers(_ scene: Object) throws -> Object {
        guard let objects = scene["objects"] as? [Object] else { return scene }
        var result = [Object]()
        var total = objects.count
        var particles = [String]()
        for owner in objects {
            if let text = owner["text"] as? Object, let source = text["script"] as? String,
               source.contains("createLayer"), let plan = try SceneScriptProgram(source).textLayer {
                total += 1
                guard total <= SceneOptions.recordLimit else { throw SceneDrawingError.budget("objects") }
                result.append(try plan.make(owner: owner))
                generators[result.count] = source
            }
            if let binding = owner["visible"] as? Object, let source = binding["script"] as? String,
               source.contains("createLayer"), owner["image"] is String {
                let program = try SceneScriptProgram(source)
                if let asset = program.particleAsset, !particles.contains(asset) {
                    guard particles.count < 8 else { throw SceneDrawingError.budget("SceneScript particle assets") }
                    particles.append(asset)
                }
                if let plan = program.layerCreation {
                    total += plan.count
                    guard total <= SceneOptions.recordLimit else { throw SceneDrawingError.budget("objects") }
                    let image = plan.image(in: program, owner: owner)
                    var generated: Object = ["image": image, "origin": "0 0 0", "castshadow": false]
                    if owner["image"] as? String == image, let size = owner["size"] as? String {
                        generated["size"] = size
                    }
                    result.append(contentsOf: repeatElement(generated, count: plan.count))
                    generators[result.count] = source
                }
            }
            result.append(owner)
        }
        try appendCopies(&result)
        guard result.count + particles.count <= SceneOptions.recordLimit else { throw SceneDrawingError.budget("objects") }
        for path in particles {
            particleTemplates[path] = result.count
            result.append(["particle": path, "origin": "0 0 0", "castshadow": false])
        }
        guard result.count != objects.count else { return scene }
        try SceneOptions.checkModels(result) { _ in true }
        var expanded = scene
        expanded["objects"] = result
        return expanded
    }
}
