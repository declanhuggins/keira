// SPDX-License-Identifier: MIT

import Foundation

/// Recognize an entire fixed vertex layout. An affine UV transform
/// commutes with perspective interpolation, so the fragment pass can route
/// lanes from UV0 without changing geometry or running a vertex program.
struct FragmentVertexLayout {
    struct Output {
        var channels: String
        var scale = SIMD4<Float>(repeating: 1)
        var velocity = SIMD4<Float>.zero
    }

    let outputs: [String: Output]
    let usesEditorUV: Bool

    init(_ data: Data, parameters: Object = [:], bindings: Bindings? = nil) throws {
        guard data.count <= 32_768, let raw = String(data: data, encoding: .utf8) else {
            throw SceneDrawingError.budget("vertex layout bytes")
        }
        // Resolve the standard header by name only. Expressions, include
        // paths and material strings never enter the Metal compiler.
        let bindings = try bindings ?? Bindings([:])
        let variant = try FragmentVariant(raw, combos: [:], bound: [], bindings: bindings, vertex: true)
        usesEditorUV = variant.libraries.contains(.vertex)
        let source = variant.source
        let pattern = #"[ \t\r\n]+|[A-Za-z_][A-Za-z_0-9]*|[0-9]+(?:\.[0-9]*)?|[-+]=|."#
        let lexer = try NSRegularExpression(pattern: pattern)
        var tokens = [String]()
        for match in lexer.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
            guard let range = Range(match.range, in: source) else { throw SceneDrawingError.invalid("vertex text") }
            let token = source[range]
            if token.first?.isWhitespace == true { continue }
            guard tokens.count < 256, token.utf8.count <= 64 else { throw SceneDrawingError.budget("vertex tokens") }
            tokens.append(String(token))
        }

        var cursor = 0
        var look: String { cursor < tokens.count ? tokens[cursor] : "" }
        func take(_ token: String) -> Bool {
            guard look == token else { return false }
            cursor += 1
            return true
        }
        func require(_ token: String) throws {
            guard take(token) else { throw SceneDrawingError.unsupported("vertex layout syntax") }
        }
        func next() throws -> String {
            guard !look.isEmpty else { throw SceneDrawingError.invalid("incomplete vertex layout") }
            defer { cursor += 1 }
            return look
        }

        let matrix = "g_ModelViewProjectionMatrix"
        var position: String?
        var uv: String?
        var hasMatrix = false
        var widths = [String: Int]()
        var time = false
        var factors = [String: Float]()
        while ["attribute", "in", "varying", "out", "uniform"].contains(look) {
            let qualifier = try next()
            if ["highp", "mediump", "lowp"].contains(look) { _ = try next() }
            let type = try next()
            let name = try next()
            try require(";")
            switch qualifier {
            case "uniform":
                if !hasMatrix, type == "mat4", name == matrix {
                    hasMatrix = true
                } else if !time, type == "float", name == "g_Time" {
                    time = true
                } else if type == "float", name.hasPrefix("g_"), name != "g_Time", name != matrix,
                          factors[name] == nil, factors.count < 8 {
                    let alias = variant.aliases[name] ?? String(name.dropFirst(2))
                    let value: Double
                    if let key = parameters.keys.first(where: { $0.lowercased() == alias.lowercased() }) {
                        value = try bindings.scalar(parameters, key)
                    } else if variant.defaults[name] != nil {
                        value = try bindings.scalar(variant.defaults, name)
                    } else { throw SceneDrawingError.unsupported("missing vertex parameter") }
                    guard abs(value) <= 1_000_000 else { throw SceneDrawingError.budget("vertex uniform") }
                    factors[name] = Float(value)
                } else { throw SceneDrawingError.unsupported("vertex transform uniform") }
            case "attribute", "in":
                if position == nil, name == "a_Position", ["vec3", "vec4"].contains(type) {
                    position = type
                } else if uv == nil, ["a_TexCoord", "a_TexCoord0"].contains(name), type == "vec2" {
                    uv = name
                } else {
                    throw SceneDrawingError.unsupported("vertex attribute layout")
                }
            default:
                guard name.hasPrefix("v_"), FragmentVariant.identifier(name), widths.count < 8,
                      let width = ["float": 1, "vec2": 2, "vec3": 3, "vec4": 4][type],
                      widths.updateValue(width, forKey: name) == nil else {
                    throw SceneDrawingError.unsupported("vertex output layout")
                }
            }
        }
        if look == "#" { throw SceneDrawingError.unsupported("vertex directive") }
        guard let position else { throw SceneDrawingError.unsupported("missing vertex position attribute") }
        guard let uv else { throw SceneDrawingError.unsupported("missing primary vertex texture coordinates") }
        guard hasMatrix else { throw SceneDrawingError.unsupported("missing vertex projection") }
        guard !widths.isEmpty else { throw SceneDrawingError.unsupported("missing vertex outputs") }
        try require("void")
        try require("main")
        try require("(")
        _ = take("void")
        try require(")")
        try require("{")

        func componentCopy() throws -> String {
            try require(uv)
            guard take(".") else { return "xy" }
            let field = try next()
            guard (1...4).contains(field.count),
                  ["xy", "st", "rg"].contains(where: { alphabet in field.allSatisfy { alphabet.contains($0) } }) else {
                throw SceneDrawingError.invalid("vertex texture swizzle")
            }
            return String(field.map { "xsr".contains($0) ? Character("x") : Character("y") })
        }
        func scalar() throws -> Float {
            let sign: Float = take("-") ? -1 : 1
            let symbol = try next()
            guard let number = factors[symbol] ?? Float(symbol), abs(number) <= 1_000_000 else {
                throw SceneDrawingError.unsupported("vertex UV factor")
            }
            return sign * number
        }
        func rate() throws -> Float {
            guard time else { throw SceneDrawingError.invalid("missing vertex clock") }
            try require("g_Time")
            var speed: Float = 1
            while take("*") { speed *= try scalar() }
            guard abs(speed) <= 1_000_000 else { throw SceneDrawingError.budget("vertex scroll") }
            return speed
        }
        var writesPosition = false
        var result = [String: Output]()
        var offsets = Set<String>()
        while !take("}") {
            let destination = try next()
            if destination == "gl_Position" {
                try require("=")
                guard !writesPosition else { throw SceneDrawingError.invalid("duplicate vertex position") }
                let mul = variant.libraries.contains(.vertex) && take("mul")
                if mul { try require("(") }
                else { try require(matrix); try require("*") }
                if position == "vec3" {
                    try require("vec4")
                    try require("(")
                    try require("a_Position")
                    try require(",")
                    guard Float(try next()) == 1 else { throw SceneDrawingError.invalid("vertex homogeneous position") }
                    try require(")")
                } else {
                    try require("a_Position")
                }
                if mul { try require(","); try require(matrix); try require(")") }
                writesPosition = true
            } else {
                guard let count = widths[destination] else { throw SceneDrawingError.invalid("vertex assignment") }
                let field = try take(".") ? next() : String("xyzw".prefix(count))
                let assignment = try next()
                var output = result[destination] ?? Output(channels: "")
                if assignment == "-=" || assignment == "+=" {
                    guard time, field.count == 1, let first = field.first,
                          let lane = Array("xyzw").firstIndex(of: first),
                          lane < output.channels.count, offsets.insert(destination + "." + field).inserted else {
                        throw SceneDrawingError.invalid("vertex scroll channel")
                    }
                    let speed = try rate()
                    output.velocity[lane] = assignment == "-=" ? -speed : speed
                    result[destination] = output
                    try require(";")
                    continue
                }
                let width = field.count
                let start = output.channels.count
                guard assignment == "=", width > 0, start + width <= count,
                      field == String("xyzw".dropFirst(start).prefix(width)) else {
                    throw SceneDrawingError.invalid("vertex assignment")
                }
                let channels: String
                if width > 1, take("vec\(width)") {
                    try require("(")
                    var packed = try componentCopy()
                    while take(",") { packed += try componentCopy() }
                    try require(")")
                    channels = packed
                } else {
                    channels = try componentCopy()
                }
                guard channels.count == width else { throw SceneDrawingError.invalid("vertex output width") }
                // A product of uniform scalars and constant per-lane factors
                // can be baked once. Only time contributes a changing offset.
                while take("*") {
                    if width == 2 && take("vec2") {
                        try require("(")
                        output.scale[start] *= try scalar()
                        try require(",")
                        output.scale[start + 1] *= try scalar()
                        try require(")")
                    } else {
                        let factor = try scalar()
                        for i in start..<(start + width) { output.scale[i] *= factor }
                    }
                }
                guard output.scale.indices.allSatisfy({ abs(output.scale[$0]) <= 1_000_000 }) else {
                    throw SceneDrawingError.budget("vertex scale")
                }
                if width == 2, usesEditorUV, take("+") {
                    try require("vec2")
                    try require("(")
                    for lane in start..<(start + 2) {
                        if lane != start { try require(",") }
                        if look == "g_Time" {
                            output.velocity[lane] = try rate()
                            offsets.insert(destination + "." + String(Array("xyzw")[lane]))
                        } else if Float(try next()) != 0 {
                            throw SceneDrawingError.unsupported("vertex UV offset")
                        }
                    }
                    try require(")")
                }
                output.channels += channels
                result[destination] = output
            }
            try require(";")
        }
        guard writesPosition, widths.allSatisfy({ result[$0.key]?.channels.count == $0.value }),
              cursor == tokens.count else {
            throw SceneDrawingError.invalid("incomplete or trailing vertex layout")
        }
        outputs = result
    }
}
