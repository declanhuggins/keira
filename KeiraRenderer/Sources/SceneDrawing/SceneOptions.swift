// SPDX-License-Identifier: MIT

import Foundation

/// Select one live graph from a large export containing alternate option
/// groups. This is only used with inert, saved properties. A group must have
/// a literal option binding. Animated or scripted visibility is never a
/// reason to discard a layer. Parent links are checked before selection.
struct SceneOptions {
    private struct Choice: Hashable {
        let property: String
        let token: String
    }

    let selected: [Object]
    let dormant: [[Object]]

    init(_ objects: [Object], bindings: Bindings) throws {
        guard objects.count <= 512 else { throw SceneDrawingError.budget("option records") }
        var indices = [Int: Int]()
        var excluded = [Int: Choice]()
        var parents = [Int: Int]()
        for (index, object) in objects.enumerated() {
            guard let id = object["id"] as? Int, id >= 0, indices.updateValue(index, forKey: id) == nil else {
                throw SceneDrawingError.invalid("layer identifier")
            }
            if let raw = object.present("parent") {
                guard let id = raw as? Int, id >= -1 else { throw SceneDrawingError.invalid("layer parent") }
                if id >= 0 { parents[index] = id }
            }
            guard let visible = object["visible"] as? Object,
                  visible.count == 2, visible["value"] is NSNumber,
                  let option = visible["user"] as? Object, option.count == 2,
                  let name = option["name"] as? String, name.utf8.count <= 256,
                  let token = option["condition"] as? String, token.utf8.count <= 512,
                  try bindings.scalar(object, "visible", 1) == 0 else { continue }
            excluded[index] = Choice(property: name, token: token)
        }
        // Audio transport does not inherit a group's visibility. Keep its
        // ancestor chain intact so transform and attachment validation still
        // sees the original hierarchy, including hidden option parents.
        var audioPath = Set<Int>()
        for index in objects.indices where objects[index].present("sound") != nil {
            var node = index
            audioPath.insert(node)
            for _ in 0..<32 {
                guard let parent = parents[node], let next = indices[parent] else { break }
                audioPath.insert(next)
                node = next
            }
        }
        var active = [Object]()
        var groups = [Choice: [Object]]()
        for (index, object) in objects.enumerated() {
            var choice = excluded[index]
            var current = index
            for _ in 0..<32 {
                guard let id = parents[current] else { break }
                guard let next = indices[id] else { throw SceneDrawingError.invalid("layer parent") }
                current = next
                choice = excluded[current] ?? choice
            }
            guard parents[current] == nil else { throw SceneDrawingError.invalid("parent cycle or depth") }
            if let choice, !audioPath.contains(index) {
                groups[choice, default: []].append(object)
                guard groups.count <= 64, groups[choice, default: []].count <= 128 else {
                    throw SceneDrawingError.budget("option groups")
                }
            } else {
                active.append(object)
                guard active.count <= 128 else { throw SceneDrawingError.budget("objects") }
            }
        }
        selected = active
        dormant = Array(groups.values)
    }
}
