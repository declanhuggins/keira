import Foundation

/// The local skeleton is a tree in parent-first order. All points on the
/// image use top-left UV coordinates. Solve rotations in pixel space.
struct EditorPuppet: Codable, Equatable, Sendable {
    struct Key: Equatable, Codable, Sendable {
        var time: Double
        var angle: Double
    }

    struct Bone: Equatable, Codable, Sendable {
        var name: String
        var parent: Int
        var x: Double
        var y: Double
        var keys: [Key] = []
        var force = 0.0
        var cycles = 1
        var stiffness = 2.5
        var damping = 0.55
        var phase = 0.0
        var limit = 160.0
        var tip: CGPoint {
            get { CGPoint(x: x, y: y) }
            set { x = newValue.x; y = newValue.y }
        }
        func angle(_ time: Double) -> Double {
            guard let first = keys.first else { return 0 }
            if time <= first.time { return first.angle }
            for i in 1..<keys.count where time <= keys[i].time {
                let a = keys[i - 1], b = keys[i]
                let t = (time - a.time) / (b.time - a.time)
                return a.angle + (b.angle - a.angle) * t * t * (3 - 2 * t)
            }
            return keys.last?.angle ?? 0
        }
        // Steady-state solution of the damped, periodically driven torsion
        // spring. This is deterministic during scrubbing and across loop seams.
        func deflection(_ time: Double) -> Double {
            let ratio = Double(cycles) / stiffness
            let elastic = 1 - ratio * ratio
            let friction = 2 * damping * ratio
            let wave = 2 * Double.pi * (Double(cycles) * time + phase)
            return force * sin(wave - atan2(friction, elastic)) / hypot(elastic, friction)
        }
        mutating func set(_ angle: Double, at time: Double) {
            guard angle.isFinite, (0...1).contains(time) else { return }
            let key = Key(time: time, angle: max(-180, min(180, angle)))
            if let i = keys.firstIndex(where: { abs($0.time - time) < 0.00001 }) {
                keys[i].angle = key.angle
            } else if keys.count < 120 {
                keys.append(key)
                keys.sort { $0.time < $1.time }
            }
        }
    }

    struct Joint {
        let base: CGPoint
        let tip: CGPoint
        let angle: Double
    }

    var rootX = 0.5
    var rootY = 0.88
    var bones = [Bone(name: "Root", parent: -1, x: 0.5, y: 0.52),
                 Bone(name: "Tip", parent: 0, x: 0.5, y: 0.14, force: 10)]
    var grid = 20
    var softness = 0.14
    // Empty means fully automatic. Each painted vertex has one bone and
    // strength, blended with the normalized automatic weights at that vertex.
    var owners: [Int] = []
    var weights: [Double] = []
    var vertexCount: Int { (grid + 1) * (grid + 1) }
    var root: CGPoint { CGPoint(x: rootX, y: rootY) }
    var isValid: Bool {
        guard (4...48).contains(grid), (1...24).contains(bones.count),
              (0...1).contains(rootX), (0...1).contains(rootY), (0.01...0.8).contains(softness),
              (owners.isEmpty || owners.count == vertexCount), owners.count == weights.count,
              owners.allSatisfy({ bones.indices.contains($0) }), weights.allSatisfy({ (0...1).contains($0) })
        else { return false }
        for (i,b) in bones.enumerated() {
            guard (i == 0 ? b.parent == -1 : (0..<i).contains(b.parent)),
                  (0...1).contains(b.x), (0...1).contains(b.y), b.name.utf8.count <= 96,
                  (0...80).contains(b.force), (1...12).contains(b.cycles), (0.25...16).contains(b.stiffness),
                  (0.05...2).contains(b.damping), (0...1).contains(b.phase), (0...180).contains(b.limit),
                  b.keys.count <= 120, b.keys.allSatisfy({ (0...1).contains($0.time) && (-180...180).contains($0.angle) }),
                  zip(b.keys, b.keys.dropFirst()).allSatisfy({ $1.time - $0.time >= 0.00001 }) else { return false }
            let base = i == 0 ? root : bones[b.parent].tip
            if hypot(b.x - base.x, b.y - base.y) < 0.001 { return false }
        }
        return true
    }

    mutating func subdivide(_ value: Int) {
        guard grid != value, (4...48).contains(value) else { return }
        if !owners.isEmpty {
            let samples = (0...value).flatMap { y in
                (0...value).map { x in
                    func index(_ a: Int) -> Int { Int((Double(a * grid) / Double(value)).rounded()) }
                    return index(y) * (grid + 1) + index(x)
                }
            }
            owners = samples.map { owners[$0] }
            weights = samples.map { weights[$0] }
        }
        grid = value
    }

    mutating func paint(at point: CGPoint, size: CGSize, bone: Int, radius: Double, strength: Double) {
        guard bones.indices.contains(bone), (0...1).contains(strength), radius > 0 else { return }
        if owners.isEmpty {
            owners = Array(repeating: 0, count: vertexCount)
            weights = Array(repeating: 0, count: vertexCount)
        }
        for i in 0..<vertexCount {
            let dx = Double(i % (grid + 1)) / Double(grid) * size.width - point.x
            let dy = Double(i / (grid + 1)) / Double(grid) * size.height - point.y
            if hypot(dx, dy) <= radius {
                owners[i] = bone
                weights[i] = strength
            }
        }
    }

    func pose(_ time: Double, size: CGSize, rest: Bool = false) -> [Joint] {
        func pixel(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * size.width, y: p.y * size.height) }
        var result: [Joint] = []
        for bone in bones {
            let base = bone.parent < 0 ? pixel(root) : result[bone.parent].tip
            let start = pixel(bone.parent < 0 ? root : bones[bone.parent].tip)
            let dx = pixel(bone.tip).x - start.x, dy = pixel(bone.tip).y - start.y
            let local = max(-bone.limit, min(bone.limit, bone.angle(time) + bone.deflection(time)))
            let angle = rest ? 0 : (bone.parent < 0 ? 0 : result[bone.parent].angle) + local * .pi / 180
            let tip = CGPoint(x: base.x + dx * cos(angle) - dy * sin(angle),
                              y: base.y + dx * sin(angle) + dy * cos(angle))
            result.append(Joint(base: base, tip: tip, angle: angle))
        }
        return result
    }

    /// Cyclic coordinate descent. Each adjustment rotates the entire subtree
    /// about its joint, preserving all rest lengths even for unreachable goals.
    mutating func reach(_ target: CGPoint, tip: Int, at time: Double, size: CGSize, chain: Bool) {
        guard bones.indices.contains(tip), size.width > 0, size.height > 0 else { return }
        for _ in 0..<(chain ? 12 : 1) {
            var i = tip
            while i >= 0 {
                let joints = pose(time, size: size)
                let base = joints[i].base, end = joints[tip].tip
                if hypot(target.x - end.x, target.y - end.y) < 0.2 { return }
                let delta = atan2(target.y - base.y, target.x - base.x) - atan2(end.y - base.y, end.x - base.x)
                let degrees = atan2(sin(delta), cos(delta)) * 180 / Double.pi
                let b = bones[i], gust = b.deflection(time)
                let current = min(b.limit, max(-b.limit, b.angle(time) + gust))
                let next = min(b.limit, max(-b.limit, current + degrees)) - gust
                bones[i].set(next, at: time)
                if !chain { break }
                i = b.parent
            }
        }
    }
}
