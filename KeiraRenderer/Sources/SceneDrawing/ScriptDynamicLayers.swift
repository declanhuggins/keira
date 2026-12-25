// SPDX-License-Identifier: MIT

import Foundation

/// Text resources must be known when the draw graph is compiled. Only
/// substitute inert font attributes, never another binding or script.
struct ScriptTextPlan {
    private var fields = Object()
    private var inherited = Set<String>()

    mutating func add(_ key: String, _ value: SceneScriptProgram.Expression) throws {
        guard fields[key] == nil, !inherited.contains(key) else { throw ScriptValue.invalid }
        switch (key, value) {
        case ("text", .literal(.text(let text))), ("color", .literal(.text(let text))):
            fields[key] = text
        case ("alpha", .literal(.number(let number))), ("pointsize", .literal(.number(let number))):
            fields[key] = number
        case ("perspective", .literal(.boolean(let flag))): fields[key] = flag
        case ("font", .member(.variable("thisLayer"), "font")),
             ("pointsize", .member(.variable("thisLayer"), "pointsize")):
            inherited.insert(key)
        default: throw SceneDrawingError.unsupported("SceneScript text layer option")
        }
    }

    func validate() throws {
        guard fields["text"] != nil else { throw SceneDrawingError.unsupported("SceneScript text layer") }
    }

    func make(owner: Object) throws -> Object {
        var layer = fields
        for key in inherited {
            guard let value = owner[key] else { continue }
            guard value is String || value is NSNumber else {
                throw SceneDrawingError.unsupported("dynamic SceneScript font")
            }
            layer[key] = value
        }
        return layer
    }
}

/// A registered emitter is compiled once, through the same archive loader
/// and budgets as a normal particle layer. Instances own only a clock, draw
/// position and appearance. Value semantics keep failed ticks transactional.
struct ScriptParticlePool {
    struct Instance {
        let id: UInt64
        let path: String
        let start: Double
        var index: Int
        var origin = Vector.zero
        var size = 1.0
    }

    private var nextID: UInt64 = 0
    private(set) var instances = [Instance]()

    static func registeredAsset(_ statements: [SceneScriptProgram.Statement]) throws -> String? {
        var asset: String?
        for case .declare(_, .call(.variable("engine")?, .registerAsset, let args)?, _) in statements {
            guard asset == nil, args.count == 1, case .literal(.text(let path)) = args[0],
                  path.utf8.count <= 512, path.hasPrefix("particles/"), path.hasSuffix(".json"),
                  path.utf8.allSatisfy({ $0 >= 32 && $0 != 92 && $0 != 58 }),
                  path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({
                      !$0.isEmpty && $0 != "." && $0 != ".."
                  }) else { throw SceneDrawingError.unsupported("SceneScript particle asset") }
            asset = path
        }
        return asset
    }

    mutating func create(_ path: String, time: Double, layers: Int) throws -> ScriptValue {
        guard instances.count < 32, nextID < UInt64.max else {
            throw SceneDrawingError.budget("SceneScript particle layers")
        }
        nextID += 1
        instances.append(Instance(id: nextID, path: path, start: time, index: layers + instances.count))
        return .spawnedParticle(nextID)
    }

    mutating func remove(_ id: UInt64) throws {
        guard let i = instances.firstIndex(where: { $0.id == id }) else { throw ScriptValue.invalid }
        let index = instances.remove(at: i).index
        for j in instances.indices where instances[j].index > index { instances[j].index -= 1 }
    }

    mutating func sort(_ id: UInt64, to index: Int, layers: Int) throws {
        guard let i = instances.firstIndex(where: { $0.id == id }), (0..<(layers + instances.count)).contains(index)
        else { throw ScriptValue.invalid }
        let old = instances[i].index
        for j in instances.indices {
            let position = instances[j].index
            if position >= index && position < old { instances[j].index += 1 }
            if position <= index && position > old { instances[j].index -= 1 }
        }
        instances[i].index = index
    }

    mutating func assign(_ id: UInt64, field: String, value: ScriptValue) throws {
        guard let i = instances.firstIndex(where: { $0.id == id }) else { throw ScriptValue.invalid }
        switch field {
        case "origin":
            let origin = try value.expanded(3)
            guard abs(origin.x) <= 10_000_000, abs(origin.y) <= 10_000_000, origin.z == 0 else { throw ScriptValue.invalid }
            instances[i].origin = origin
        case "size":
            let size = try value.scalar()
            guard (0...1000).contains(size) else { throw ScriptValue.invalid }
            instances[i].size = size
        default: throw SceneDrawingError.unsupported("SceneScript particle property")
        }
    }
}
