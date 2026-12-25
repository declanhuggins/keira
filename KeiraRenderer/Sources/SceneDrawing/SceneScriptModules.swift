// SPDX-License-Identifier: MIT

import Foundation

extension ScriptValue {
    static func weVector(_ method: SceneScriptProgram.Method, _ args: [Self]) throws -> Self {
        guard args.count == 1 else { throw invalid }
        switch (method, args[0]) {
        case (.angleVector2, .number(let degrees)):
            guard degrees.isFinite else { throw invalid }
            let radians = degrees.truncatingRemainder(dividingBy: 360) * (.pi / 180)
            return .vector(Vector(cos(radians), sin(radians), 0, 0), 2)
        case (.vectorAngle2, .vector(let v, 2)):
            guard v.x.isFinite, v.y.isFinite else { throw invalid }
            return .number(v.x == 0 && v.y == 0 ? 0 : atan2(v.y, v.x) * (180 / .pi))
        default: throw invalid
        }
    }

    static func weMath(_ method: SceneScriptProgram.Method, _ args: [Self]) throws -> Self {
        guard args.count == 3 else { throw invalid }
        let a = try args[0].scalar(), b = try args[1].scalar(), x = try args[2].scalar()
        switch method {
        case .mix: return .number(a + (b - a) * x)
        case .smoothStep:
            if a == b { return .number(x < a ? 0 : 1) }
            let t = ((x - a) / (b - a)).clamped(to: 0...1)
            return .number(t * t * (3 - 2 * t))
        default: throw invalid
        }
    }

    static func weColor(_ method: SceneScriptProgram.Method, _ args: [Self]) throws -> Self {
        guard args.count == 1, case .vector(let v, 3) = args[0] else { throw invalid }
        switch method {
        case .normalizeColor: return .vector(v / 255, 3)
        case .expandColor: return .vector(v * 255, 3)
        case .rgb2hsv: return .vector(v.rgbToHSV(), 3)
        case .hsv2rgb: return .vector(v.hsvToRGB(), 3)
        default: throw invalid
        }
    }
}

extension Vector {
    func rgbToHSV() -> Vector {
        let high = Swift.max(x, y, z), low = Swift.min(x, y, z)
        let delta = high - low
        guard delta > 0 else { return Vector(0, 0, high, 0) }
        let sector: Double
        if high == x { sector = (y - z) / delta }
        else if high == y { sector = (z - x) / delta + 2 }
        else { sector = (x - y) / delta + 4 }
        let hue = sector / 6
        return Vector(hue - floor(hue), delta / high, high, 0)
    }

    func hsvToRGB() -> Vector {
        let sector = 6 * (x - floor(x))
        func component(_ offset: Double) -> Double {
            let k = (offset + sector).truncatingRemainder(dividingBy: 6)
            return z * (1 - y * Swift.min(k, 4 - k).clamped(to: 0...1))
        }
        return Vector(component(5), component(3), component(1), 0)
    }
}
