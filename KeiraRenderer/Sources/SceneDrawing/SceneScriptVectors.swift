// SPDX-License-Identifier: MIT

import Foundation

extension ScriptValue {
    /// Angles in the vector API are degrees. Spherical coordinates use
    /// positive Y as the pole and measure azimuth from positive X toward Z.
    static func fromSpherical(_ args: [Self]) throws -> Self {
        guard args.count == 3 else { throw Self.invalid }
        let radius = try args[0].scalar()
        let theta = try args[1].scalar() * .pi / 180
        let phi = try args[2].scalar() * .pi / 180
        let horizontal = radius * sin(theta)
        return .vector(Vector(horizontal * cos(phi), radius * cos(theta), horizontal * sin(phi), 0), 3)
    }

    func vectorMethod(_ method: SceneScriptProgram.Method, _ args: [Self]) throws -> Self {
        guard case .vector(let a, let width) = self else { throw Self.invalid }
        func dot(_ x: Vector, _ y: Vector) -> Double {
            (0..<width).reduce(0.0) { $0 + x[$1] * y[$1] }
        }
        func mapped(_ value: (Int) -> Double) -> Self {
            var result = Vector.zero
            for i in 0..<width { result[i] = value(i) }
            return .vector(result, width)
        }
        func degrees(_ cosine: Double) -> Double {
            acos(min(1, max(-1, cosine))) * 180 / .pi
        }
        if args.isEmpty {
            switch method {
            case .copy: return self
            case .lengthSqr: return .number(dot(a, a))
            case .length: return .number(sqrt(dot(a, a)))
            case .normalize:
                let length = sqrt(dot(a, a))
                return .vector(length > 0 ? a / length : .zero, width)
            case .negate: return .vector(-a, width)
            case .abs: return mapped { abs(a[$0]) }
            case .sign: return mapped { a[$0] < 0 ? -1 : (a[$0] > 0 ? 1 : 0) }
            case .round: return mapped { a[$0].rounded() }
            case .floor: return mapped { floor(a[$0]) }
            case .ceil: return mapped { ceil(a[$0]) }
            case .fract: return mapped { a[$0] - floor(a[$0]) }
            case .isFinite: return .boolean((0..<width).allSatisfy { a[$0].isFinite })
            case .angle where width == 2: return .number(atan2(a.y, a.x) * 180 / .pi)
            case .perpendicular where width == 2: return .vector(Vector(a.y, -a.x, 0, 0), 2)
            case .toSpherical where width == 3:
                let r = sqrt(dot(a, a))
                guard r > 0 else { return .vector(.zero, 3) }
                return .vector(Vector(r, degrees(a.y / r), atan2(a.z, a.x) * 180 / .pi, 0), 3)
            case .toString:
                let fields = (0..<width).map { Int(exactly: a[$0])?.description ?? String(a[$0]) }
                return .text(fields.joined(separator: " "))
            default: throw Self.invalid
            }
        }

        if method == .equals && args.count == 1 {
            guard case .vector(let b, let otherWidth) = args[0], otherWidth == width else { return .boolean(false) }
            return .boolean((0..<width).allSatisfy { abs(a[$0] - b[$0]) < 0.00001 })
        }
        if method == .rotate && width == 2 && args.count == 1 {
            let angle = try args[0].scalar() * .pi / 180
            let c = cos(angle), s = sin(angle)
            return .vector(Vector(c * a.x - s * a.y, s * a.x + c * a.y, 0, 0), 2)
        }

        // The four arithmetic methods also accept a Vec2 on a Vec3. Use
        if args.count == width, [.add, .subtract, .multiply, .divide].contains(method) {
            var components = Vector.zero
            for i in args.indices { components[i] = try args[i].scalar() }
            return try vectorMethod(method, [.vector(components, width)])
        }
        // the appropriate identity element to leave the Z component intact.
        let b: Vector
        if width == 3, case .vector(let xy, 2) = args[0],
           [.add, .subtract, .multiply, .divide].contains(method) {
            let z: Double = method == .multiply || method == .divide ? 1 : 0
            b = Vector(xy.x, xy.y, z, 0)
        } else {
            b = try args[0].expanded(width)
        }
        switch (method, args.count) {
        case (.add, 1): return .vector(a + b, width)
        case (.subtract, 1): return .vector(a - b, width)
        case (.multiply, 1): return .vector(a * b, width)
        case (.divide, 1): return .vector(a / b, width)
        case (.dot, 1): return .number(dot(a, b))
        case (.distance, 1): return .number(sqrt(dot(a - b, a - b)))
        case (.distanceSqr, 1): return .number(dot(a - b, a - b))
        case (.min, 1): return mapped { min(a[$0], b[$0]) }
        case (.max, 1): return mapped { max(a[$0], b[$0]) }
        case (.mod, 1): return mapped { a[$0] - b[$0] * floor(a[$0] / b[$0]) }
        case (.step, 1): return mapped { a[$0] < b[$0] ? 0 : 1 }
        case (.reflect, 1): return .vector(a - b * (2 * dot(a, b)), width)
        case (.project, 1):
            let squared = dot(b, b)
            return .vector(squared > 0 ? b * (dot(a, b) / squared) : .zero, width)
        case (.angleBetween, 1) where width == 2:
            return .number(atan2(a.x * b.y - a.y * b.x, dot(a, b)) * 180 / .pi)
        case (.angleBetween, 1) where width == 3:
            let product = sqrt(dot(a, a)) * sqrt(dot(b, b))
            return .number(product > 0 ? degrees(dot(a, b) / product) : 0)
        case (.cross, 1) where width == 3:
            return .vector(Vector(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x, 0), 3)
        case (.refract, 2) where width == 3:
            let ratio = try args[1].scalar(), cosine = dot(a, b)
            let k = 1 - ratio * ratio * (1 - cosine * cosine)
            guard k >= 0 else { return .vector(.zero, 3) }
            return .vector(a * ratio - b * (ratio * cosine + sqrt(k)), 3)
        case (.mix, 2): return try .vector(a + (b - a) * args[1].expanded(width), width)
        case (.clamp, 2):
            let upper = try args[1].expanded(width)
            return mapped { min(upper[$0], max(b[$0], a[$0])) }
        case (.smoothStep, 2):
            let upper = try args[1].expanded(width)
            guard (0..<width).allSatisfy({ b[$0] < upper[$0] }) else { throw Self.invalid }
            return mapped { i in
                let t = min(1.0, max(0.0, (a[i] - b[i]) / (upper[i] - b[i])))
                return t * t * (3 - 2 * t)
            }
        default: throw Self.invalid
        }
    }
}
