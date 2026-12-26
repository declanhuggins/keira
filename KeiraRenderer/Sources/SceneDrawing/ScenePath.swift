// SPDX-License-Identifier: MIT

import Foundation

/// A path is expressed in its layer's local coordinate system. Each curve
/// owns one arc-length table, shared by every child on the serial render queue.
final class ScenePath {
    private struct Handle {
        let track: Track
        let relative: Bool

        init?(_ object: Object, incoming: Bool, bindings: Bindings) throws {
            let offsets = incoming ? ["handlein", "in", "tangentin"] : ["handleout", "out", "tangentout"]
            let controls = incoming ? ["controlin", "control1"] : ["controlout", "control2"]
            guard let key = (offsets + controls).first(where: { object[$0] != nil }) else { return nil }
            relative = offsets.contains(key)
            track = try bindings.track(object, key, .zero, count: 3)
        }

        func position(at time: Double, anchor: Vector) -> Vector {
            track.at(time) + (relative ? anchor : .zero)
        }
    }

    private struct Knot {
        let point: Track
        let incoming: Handle?
        let outgoing: Handle?
        let automatic: Bool

        var isStatic: Bool {
            point.isConstant && incoming?.track.isConstant != false && outgoing?.track.isConstant != false
        }

        init(_ raw: Any, bindings: Bindings) throws {
            let object = raw as? Object ?? ["position": raw]
            guard let key = ["position", "point", "origin"].first(where: { object[$0] != nil }) else {
                throw SceneDrawingError.invalid("path point")
            }
            point = try bindings.track(object, key, .zero, count: 3, relative: true)
            incoming = try Handle(object, incoming: true, bindings: bindings)
            outgoing = try Handle(object, incoming: false, bindings: bindings)
            automatic = (object["handles"] as? String)?.lowercased() == "auto"
        }
    }

    private struct Cubic {
        let a, b, c, d: Vector

        func position(_ t: Double) -> Vector {
            let u = 1 - t
            return a * (u * u * u) + b * (3 * u * u * t) + c * (3 * u * t * t) + d * (t * t * t)
        }

        func tangent(_ t: Double) -> Vector {
            let u = 1 - t
            return (b - a) * (u * u) + (c - b) * (2 * u * t) + (d - c) * (t * t)
        }
    }

    /// Each span stores the parameter interval for one chord. Distance is
    /// measured across the entire path, including the optional closing curve.
    private struct Span {
        let distance: Double
        let curve: Int
        let start, end: Double
    }

    private let knots: [Knot]
    private let closed: Bool
    private var curves = [Cubic]()
    private var spans = [Span]()
    private var lastSample: Double?
    let isStatic: Bool
    var count: Int { knots.count }

    init?(_ layer: Object, bindings: Bindings) throws {
        guard let raw = layer["path"] else { return nil }
        let spec: Object
        if let path = raw as? Object {
            spec = path
        } else if let array = raw as? [Any] {
            spec = ["points": array, "closed": layer["closed"] ?? false]
        } else if layer["points"] != nil {
            spec = layer
        } else {
            throw SceneDrawingError.unsupported("this path layer")
        }
        guard let points = spec["points"] as? [Any], points.count >= 2 else {
            throw SceneDrawingError.invalid("path points")
        }
        guard points.count <= 256 else { throw SceneDrawingError.budget("path points") }
        try spec.rejectActive(["animation"])
        closed = try bindings.scalar(spec, "closed") != 0
        knots = try points.map { try Knot($0, bindings: bindings) }
        isStatic = knots.allSatisfy(\.isStatic)
    }

    private func rebuild(at time: Double) {
        curves.removeAll(keepingCapacity: true)
        spans.removeAll(keepingCapacity: true)
        let points = knots.map { $0.point.at(time) }
        let count = points.count
        func tangent(_ index: Int) -> Vector {
            let previous = index > 0 ? index - 1 : (closed ? count - 1 : 0)
            let next = index + 1 < count ? index + 1 : (closed ? 0 : count - 1)
            return (points[next] - points[previous]) / 6
        }
        var distance = 0.0
        for i in 0..<(closed ? count : count - 1) {
            let j = (i + 1) % count
            let a = points[i], d = points[j]
            let outHandle = knots[i].outgoing?.position(at: time, anchor: a)
            let inHandle = knots[j].incoming?.position(at: time, anchor: d)
            let linear = outHandle == nil && inHandle == nil && !knots[i].automatic && !knots[j].automatic
            let b = outHandle ?? (a + (knots[i].automatic ? tangent(i) : (d - a) / 3))
            let c = inHandle ?? (d - (knots[j].automatic ? tangent(j) : (d - a) / 3))
            let curve = Cubic(a: a, b: b, c: c, d: d)
            curves.append(curve)

            // Fixed upper bound even for looping curves, identical endpoints
            // and extremely large handles. Straight segments cost one chord.
            let steps = linear ? 1 : 48
            var previous = a
            for k in 1...steps {
                let t = Double(k) / Double(steps)
                let current = curve.position(t)
                let delta = current - previous
                let length = sqrt(delta.x * delta.x + delta.y * delta.y + delta.z * delta.z)
                if distance + length > distance {
                    distance += length
                    spans.append(Span(distance: distance, curve: i, start: Double(k - 1) / Double(steps), end: t))
                }
                previous = current
            }
        }
        lastSample = time
    }

    func sample(at time: Double, progress: Double) -> (point: Vector, degrees: Double) {
        if lastSample == nil || (!isStatic && lastSample != time) { rebuild(at: time) }
        guard let end = spans.last else { return (knots[0].point.at(time), 0) }
        let distance = min(1, max(0, progress)) * end.distance
        var low = 0, high = spans.count - 1
        while low < high {
            let mid = (low + high) / 2
            if spans[mid].distance < distance { low = mid + 1 } else { high = mid }
        }
        let span = spans[low]
        let start = low == 0 ? 0 : spans[low - 1].distance
        let fraction = (distance - start) / (span.distance - start)
        let t = span.start + (span.end - span.start) * fraction
        let curve = curves[span.curve]
        var direction = curve.tangent(t)
        if abs(direction.x) + abs(direction.y) < 1e-9 {
            direction = curve.position(span.end) - curve.position(span.start)
        }
        return (curve.position(t), atan2(direction.y, direction.x) * 180 / .pi)
    }
}

struct ScenePathFollower {
    private let enabled: Track
    private let progress: Track
    private let align: Track
    let requiresPath: Bool

    var isStatic: Bool { enabled.isConstant && progress.isConstant && align.isConstant }

    init(_ layer: Object, bindings: Bindings) throws {
        try layer.rejectActive(["pathdeform", "pathdeformation"])
        let key = layer["pathfollow"] == nil ? "followpath" : "pathfollow"
        enabled = try bindings.track(layer, key, .white)
        progress = try bindings.track(layer, "pathprogress", .zero)
        align = try bindings.track(layer, "pathalign", .zero)
        let configured = layer[key] != nil || layer["pathprogress"] != nil || layer["pathalign"] != nil
        requiresPath = configured && (!enabled.isConstant || enabled.at(0).x != 0)
    }

    func apply(_ path: ScenePath, at time: Double, origin: inout Vector, angles: inout Vector) {
        guard enabled.at(time).x != 0 else { return }
        let sample = path.sample(at: time, progress: progress.at(time).x)
        origin += sample.point
        if align.at(time).x != 0 { angles.z += sample.degrees }
    }
}
