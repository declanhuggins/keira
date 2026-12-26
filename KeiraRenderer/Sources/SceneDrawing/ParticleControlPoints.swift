// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation

extension Dictionary where Key == String, Value == Any {
    // An exported child may start at a different slot in an all-origin
    // table. Only this identity mapping is independent of the start index.
    func requireNeutralParticlePoints(_ bindings: Bindings, startingAt start: Int) throws {
        var ids = Set<Int>()
        for point in try particleControlPoints() {
            guard let id = point["id"] as? Int, (0...31).contains(id), ids.insert(id).inserted,
                  point.keys.allSatisfy({ ["id", "flags", "offset"].contains($0) }),
                  try bindings.scalar(point, "flags") == 0,
                  try bindings.vector(point, "offset") == .zero else {
                throw SceneDrawingError.unsupported("child control point mapping")
            }
        }
        guard ids.contains(start) else { throw SceneDrawingError.invalid("child control point index") }
    }

    /// Exports can leave null slots after deleting control points.
    /// References use explicit IDs. Count every slot before skipping holes.
    func particleControlPoints() throws -> [Object] {
        guard let value = present("controlpoint") else { return [] }
        guard let slots = value as? [Any] else { throw SceneDrawingError.invalid("controlpoint") }
        guard slots.count <= 32 else { throw SceneDrawingError.budget("controlpoint") }
        return try slots.compactMap { slot in
            if slot is NSNull { return nil }
            guard let point = slot as? Object else { throw SceneDrawingError.invalid("controlpoint") }
            return point
        }
    }
}

/// Resolve instance positions once per draw. Shared particle definitions
/// retain their defaults, including the emitter origin and pointer locks.
struct ParticleControlPoints {
    private struct Entry {
        let id: Int
        let position: Track
        let world: Bool
    }
    private var entries: [Entry] = []

    init(_ spec: Object, overrides: Object, bindings: Bindings) throws {
        guard overrides.keys.contains(where: { $0.hasPrefix("controlpoint") }) else { return }
        for point in try spec.particleControlPoints() {
            guard let id = try Int(exactly: bindings.scalar(point, "id")), (1...7).contains(id) else { continue }
            let key = "controlpoint\(id)"
            guard overrides.present(key) != nil else { continue }
            let flags = try Int(exactly: bindings.scalar(point, "flags")) ?? 0
            guard try bindings.scalar(point, "locktopointer", Double(flags & 1)) == 0 else { continue }
            let track = try bindings.track(overrides, key, .zero, count: 3)
            let world = try bindings.scalar(point, "worldspace", Double(flags & 2)) != 0
            entries.append(Entry(id: id, position: track, world: world))
        }
    }

    func positions(at time: Double, transform: CGAffineTransform, camera: CGAffineTransform?) -> [Int: Vector] {
        guard !entries.isEmpty else { return [:] }
        var positions: [Int: Vector] = [:]
        for entry in entries {
            var point = entry.position.at(time)
            if entry.world {
                guard abs(transform.a * transform.d - transform.b * transform.c) > 1e-12 else { continue }
                let local = CGPoint(x: point.x, y: point.y)
                    .applying(camera ?? .identity).applying(transform.inverted())
                point.x = local.x
                point.y = local.y
            }
            if abs(point.x) <= 16_777_216 && abs(point.y) <= 16_777_216 && abs(point.z) <= 16_777_216 {
                positions[entry.id] = point
            }
        }
        return positions
    }
}

/// A layer override replaces the control point only. The operator offset
/// remains relative to that point.
struct ParticleAnchor {
    let id: Int
    let offset: Vector
    let followsPointer: Bool

    init(id: Int, points: [Object], bindings: Bindings) throws {
        guard (0...31).contains(id) else { throw SceneDrawingError.invalid("particle control point") }
        let point = try points.first { try bindings.scalar($0, "id") == Double(id) }
        guard id == 0 || point != nil else { throw SceneDrawingError.invalid("missing particle control point") }
        let record = point ?? [:]
        guard let flags = try Int(exactly: bindings.scalar(record, "flags")), (0...3).contains(flags) else {
            throw SceneDrawingError.unsupported("particle control point flags")
        }
        self.id = id
        offset = try bindings.vector(record, "offset")
        followsPointer = try bindings.scalar(record, "locktopointer", Double(flags & 1)) != 0
    }

    func position(_ cursor: Vector?, _ points: [Int: Vector]) -> Vector {
        if followsPointer { return offset + (cursor ?? .zero) }
        return points[id] ?? offset
    }
}
