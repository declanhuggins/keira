// SPDX-License-Identifier: MIT

import Foundation

/// Recognize an entire fixed vertex layout. A direct component selection
/// commutes with perspective interpolation, so the fragment pass can route
/// lanes from UV0 without changing geometry or running a vertex program.
struct FragmentVertexLayout {
    let uvChannels: [String: String]

    init(_ data: Data) throws {
        guard data.count <= 32_768, let source = String(data: data, encoding: .utf8) else {
            throw SceneDrawingError.budget("vertex layout bytes")
        }
        // Keep comments separate from adjacent tokens. Unknown punctuation,
        // directives, macros and trailing text cannot silently disappear.
        let pattern = #"(?s)//[^\r\n]*|/\*.*?(?:\*/|\z)|[ \t\r\n]+|[A-Za-z_][A-Za-z_0-9]*|1(?:\.0+)?|."#
        let lexer = try NSRegularExpression(pattern: pattern)
        var tokens = [String]()
        for match in lexer.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
            guard let range = Range(match.range, in: source) else { throw SceneDrawingError.invalid("vertex text") }
            let token = source[range]
            if token.hasPrefix("/*") {
                guard token.count >= 4 && token.hasSuffix("*/") else {
                    throw SceneDrawingError.invalid("unfinished vertex comment")
                }
                continue
            }
            if token.hasPrefix("//") || token.utf8.allSatisfy({ $0 == 32 || $0 == 9 || $0 == 10 || $0 == 13 }) { continue }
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
        var outputs = [String: Int]()
        while ["attribute", "in", "varying", "out", "uniform"].contains(look) {
            let qualifier = try next()
            if ["highp", "mediump", "lowp"].contains(look) { _ = try next() }
            let type = try next()
            let name = try next()
            try require(";")
            switch qualifier {
            case "uniform":
                guard !hasMatrix, type == "mat4", name == matrix else {
                    throw SceneDrawingError.unsupported("vertex transform uniform")
                }
                hasMatrix = true
            case "attribute", "in":
                if position == nil, name == "a_Position", ["vec3", "vec4"].contains(type) {
                    position = type
                } else if uv == nil, ["a_TexCoord", "a_TexCoord0"].contains(name), type == "vec2" {
                    uv = name
                } else {
                    throw SceneDrawingError.unsupported("vertex attribute layout")
                }
            default:
                guard name.hasPrefix("v_"), FragmentVariant.identifier(name), outputs.count < 8,
                      let width = ["float": 1, "vec2": 2, "vec3": 3, "vec4": 4][type],
                      outputs.updateValue(width, forKey: name) == nil else {
                    throw SceneDrawingError.unsupported("vertex output layout")
                }
            }
        }
        if look == "#" { throw SceneDrawingError.unsupported("vertex directive") }
        guard let position else { throw SceneDrawingError.unsupported("missing vertex position attribute") }
        guard let uv else { throw SceneDrawingError.unsupported("missing primary vertex texture coordinates") }
        guard hasMatrix else { throw SceneDrawingError.unsupported("missing vertex projection") }
        guard !outputs.isEmpty else { throw SceneDrawingError.unsupported("missing vertex outputs") }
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
        var writesPosition = false
        var result = [String: String]()
        while !take("}") {
            let destination = try next()
            try require("=")
            if destination == "gl_Position" {
                guard !writesPosition else { throw SceneDrawingError.invalid("duplicate vertex position") }
                try require(matrix)
                try require("*")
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
                writesPosition = true
            } else {
                guard let width = outputs[destination], result[destination] == nil else {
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
                result[destination] = channels
            }
            try require(";")
        }
        guard writesPosition, result.count == outputs.count, cursor == tokens.count else {
            throw SceneDrawingError.invalid("incomplete or trailing vertex layout")
        }
        uvChannels = result
    }
}
