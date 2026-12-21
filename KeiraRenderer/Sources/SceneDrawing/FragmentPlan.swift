// SPDX-License-Identifier: MIT

import Foundation

/// A bounded, acyclic graph of per-pixel arithmetic. The only possible
/// texture reads are from four slots explicitly supplied by the host.
/// There are no dynamic branches, indirect calls, file reads or backward edges.
struct FragmentPlan {
    struct Step {
        let args: SIMD4<UInt32>
        var literal: SIMD4<Float>
    }

    private struct Ref {
        // 0...63 are registers. A higher operand encodes a scalar
        // broadcast (lane + 1 above the six register bits). Negative
        // operands refer to literals that emit() stores inline.
        let slot: Int
        let width: Int
    }

    /// A missing producer may be resolved once by a fixed layout. Keep
    /// ordinary parser and budget failures separate from link requests.
    private struct MissingVertexInput: Error {
        let reason: String
        init(_ reason: String) { self.reason = reason }
    }

    // The operation numbers are part of the private ABI with FragmentPass.
    private enum Op: UInt32 {
        case constant, uv, sample, swizzle, join, add, subtract, multiply, divide
        case sin, cos, fract, abs, max, min, pow, dot, mix, clamp, smoothstep, length, floor
        case ceil, round, sign, step, mod, sqrt, inversesqrt, exp, exp2, log, log2, saturate
        case normalize, distance, cross, reflect, tan, asin, acos, atan, atan2, radians, degrees
        case pixel, replace, trunc, fmod, blendRGB, unpackNormal
    }

    private enum Dimension {
        case screen, texel, halfTexel, texture(Int)
    }

    private let tokens: [String]
    private var cursor = 0
    private var variables: [String: Ref] = [:]
    private var uniformArrays: [String: [Ref]] = [:]
    private var samplers: [String: Int] = [:]
    private var uniforms: [Int: Track] = [:]
    private var dimensions: [Int: Dimension] = [:]
    private var constants: [String: Float] = [:]
    private var immutable = Set<String>()
    private var unbound = Set<String>()
    private var vertexInputs: [String: Int] = [:]
    private var packedUV = Set<String>()
    private var libraries = Set<FragmentVariant.Library>()
    private var usedLibraries = Set<FragmentVariant.Library>()
    private(set) var samplerDefaults: [Int: String] = [:]
    private var clockSlot: Int?
    private var literals: [Float] = []
    private var linked = false
    private var writtenOutput = Set<Int>()
    private(set) var usesNormalMap = false
    private(set) var usesEditorUV = false
    private var scrolls: [Int: SIMD4<Float>] = [:]
    private(set) var steps: [Step] = []
    private(set) var requiredTextures = Set<Int>()
    private var look: String { cursor < tokens.count ? tokens[cursor] : "" }
    var isStatic: Bool { clockSlot == nil && scrolls.isEmpty && uniforms.values.allSatisfy(\.isConstant) }

    init(_ raw: String, parameters: Object, bindings: Bindings,
         combos: Object = [:], boundTextures: Set<Int> = [0], siblings: FragmentCombinations.Flags? = nil,
         vertexLayoutProvider: (() throws -> FragmentVertexLayout?)? = nil) throws {
        let variant = try FragmentVariant(raw, combos: combos, bound: boundTextures, bindings: bindings, siblings: siblings)
        // Editor fragments can use only the primary UV and still depend on
        // animation in the companion vertex stage. Resolve it before assuming
        // an identity UV. A missing companion keeps the ordinary quad path.
        let checkPrimary = variant.libraries.contains(.fragment) && variant.source.contains("v_TexCoord")
        let primary = checkPrimary ? try vertexLayoutProvider?() : nil
        do {
            self = try Self(variant, parameters: parameters, bindings: bindings, layout: primary)
        } catch let missing as MissingVertexInput {
            guard !checkPrimary, let layout = try vertexLayoutProvider?() else {
                throw SceneDrawingError.unsupported(missing.reason)
            }
            do {
                self = try Self(variant, parameters: parameters, bindings: bindings, layout: layout)
            } catch is MissingVertexInput {
                throw SceneDrawingError.invalid("unresolved vertex output")
            }
        }
    }

    private init(_ variant: FragmentVariant, parameters: Object, bindings: Bindings,
                 layout: FragmentVertexLayout?) throws {
        guard parameters.count <= 64 else { throw SceneDrawingError.budget("fragment parameters") }
        var parameterKeys = [String: String]()
        for key in parameters.keys {
            guard key.utf8.count <= 256, parameterKeys.updateValue(key, forKey: key.lowercased()) == nil else {
                throw SceneDrawingError.invalid("fragment parameter name")
            }
        }
        let source = variant.source
        var parts: [String] = []
        let pattern = #"\s+|[a-zA-Z_]\w*|(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?[fF]?|[-+*/]=|."#
        let lexer = try NSRegularExpression(pattern: pattern)
        for match in lexer.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
            guard let range = Range(match.range, in: source) else { throw SceneDrawingError.invalid("fragment text") }
            let token = String(source[range])
            if token.first?.isWhitespace == true { continue }
            guard token.utf8.count <= 128, parts.count < 1024 else {
                throw SceneDrawingError.budget("fragment tokens")
            }
            parts.append(token)
        }
        tokens = parts
        linked = layout != nil
        usesEditorUV = layout?.usesEditorUV == true && variant.libraries.contains(.fragment)
        samplerDefaults = variant.textures
        constants = variant.symbols
        libraries = variant.libraries
        let uv = try emit(.uv, width: 2)
        if layout == nil {
            variables["v_TexCoord"] = uv
            variables["v_TexCoord0"] = uv
        }
        for i in 0..<4 { samplers["g_Texture\(i)"] = i }
        while ["uniform", "varying", "in", "const"].contains(look) {
            let qualifier = try next()
            if ["lowp", "mediump", "highp"].contains(look) { _ = try next() }
            let kind = try next()
            let name = try next()
            guard FragmentVariant.identifier(name), !name.hasPrefix("gl_"),
                  kind == "sampler2D" || samplers[name] == nil else {
                throw SceneDrawingError.invalid("fragment input name")
            }
            guard immutable.insert(name).inserted else { throw SceneDrawingError.invalid("fragment redeclaration") }
            if qualifier == "const" {
                let width = try vectorWidth(kind)
                try require("=")
                let value = try expression()
                guard value.width == width else { throw SceneDrawingError.invalid("fragment constant width") }
                variables[name] = value
                try require(";")
                continue
            }
            var arrayLength: Int?
            if take("[") {
                guard qualifier == "uniform", kind != "sampler2D", !samplers.keys.contains(name),
                      !["g_Time", "v_TexCoord", "v_TexCoord0"].contains(name) else {
                    throw SceneDrawingError.unsupported("fragment vertex or sampler array")
                }
                let token = try next()
                let length = Int(token) ?? constants[token].flatMap { Int(exactly: $0) }
                guard let length, (1...16).contains(length) else { throw SceneDrawingError.invalid("fragment array size") }
                try require("]")
                arrayLength = length
            }
            switch look {
            case "=": throw SceneDrawingError.unsupported("fragment input initializer")
            case ",": throw SceneDrawingError.unsupported("fragment declaration list")
            default: try require(";")
            }
            if kind == "sampler2D" {
                guard qualifier == "uniform", samplers[name] != nil else {
                    throw SceneDrawingError.unsupported("sampler \(name)")
                }
            } else if name == "g_Time" {
                guard qualifier == "uniform", kind == "float" else { throw SceneDrawingError.invalid("fragment clock") }
            } else if let layout, qualifier != "uniform" {
                let width = try vectorWidth(kind)
                guard let output = layout.outputs[name], output.channels.count == width else {
                    throw SceneDrawingError.invalid("mismatched vertex output")
                }
                var value = output.channels == "xy" ? uv : try swizzle(uv, output.channels)
                if output.scale != SIMD4(repeating: 1) {
                    let scale = try emit(.constant, width: width)
                    steps[scale.slot].literal = width == 1 ? SIMD4(repeating: output.scale.x) : output.scale
                    value = try binary("*", value, scale)
                }
                if output.velocity != .zero {
                    let shift = try emit(.constant, width: width)
                    scrolls[shift.slot] = width == 1 ? SIMD4(repeating: output.velocity.x) : output.velocity
                    value = try binary("+", value, shift)
                }
                variables[name] = value
            } else if name == "v_TexCoord" || name == "v_TexCoord0" {
                let width = try vectorWidth(kind)
                guard qualifier != "uniform", width >= 2 else {
                    throw SceneDrawingError.invalid("fragment UV input")
                }
                if width > 2 { packedUV.insert(name) }
            } else {
                let width = try vectorWidth(kind)
                guard qualifier == "uniform" else {
                    // A material parameter cannot supply a per-vertex value.
                    // Fail on any read, even when a parameter shares its name.
                    vertexInputs[name] = width
                    continue
                }
                if let dimension = try dimension(name, width: width) {
                    guard arrayLength == nil else { throw SceneDrawingError.invalid("fragment dimension array") }
                    let ref = try emit(.constant, width: width)
                    dimensions[ref.slot] = dimension
                    variables[name] = ref
                    continue
                }
                var names = [name.lowercased()]
                if name.hasPrefix("g_") { names.append(String(name.dropFirst(2)).lowercased()) }
                if let alias = variant.aliases[name] { names.insert(alias.lowercased(), at: 0) }
                let key = names.lazy.compactMap({ parameterKeys[$0] }).first
                if let length = arrayLength {
                    guard let key else { unbound.insert(name); continue }
                    guard let values = parameters[key] as? [Any], values.count == length,
                          !values.contains(where: { $0 is NSNull }) else {
                        throw SceneDrawingError.invalid("fragment uniform array values")
                    }
                    // Constant indices become direct register references.
                    // No array or user-controlled index reaches the kernel.
                    var elements: [Ref] = []
                    for value in values {
                        let binding = try bindings.track([key: value], key, .zero, count: width)
                        let ref = try emit(.constant, width: width)
                        uniforms[ref.slot] = binding
                        elements.append(ref)
                    }
                    uniformArrays[name] = elements
                    continue
                }
                let binding: Track
                if let key {
                    binding = try bindings.track(parameters, key, .zero, count: width)
                } else if variant.defaults[name] != nil {
                    binding = try bindings.track(variant.defaults, name, .zero, count: width)
                } else {
                    // Inactive variants can leave unused declarations. No
                    // register or substitute value is created for these.
                    unbound.insert(name)
                    continue
                }
                let ref = try emit(.constant, width: width)
                uniforms[ref.slot] = binding
                variables[name] = ref
            }
        }
        try require("void")
        try require("main")
        try require("(")
        _ = take("void")
        try require(")")
        try require("{")
        while !take("}") {
            let isConstant = take("const")
            let declaredWidth: Int?
            if ["float", "vec2", "vec3", "vec4"].contains(look) {
                declaredWidth = try vectorWidth(next())
            } else { declaredWidth = nil }
            let name = try next()
            guard name.first?.isLetter == true || name.first == "_", !immutable.contains(name),
                  !isConstant || declaredWidth != nil,
                  name == "gl_FragColor" || declaredWidth != nil || variables[name] != nil else {
                throw SceneDrawingError.unsupported("fragment statement \(name)")
            }
            let field = try take(".") ? next() : nil
            let assignment = try next()
            guard ["=", "+=", "-=", "*=", "/="].contains(assignment) else {
                throw SceneDrawingError.unsupported("fragment assignment")
            }
            var value = try expression()
            try require(";")
            if assignment != "=" {
                guard var left = variables[name], name != "gl_FragColor" || writtenOutput.count == 4 else {
                    throw SceneDrawingError.invalid("fragment variable")
                }
                if let field { left = try swizzle(left, field) }
                value = try binary(String(assignment.prefix(1)), left, value)
            }
            if let field {
                if name == "gl_FragColor" && variables[name] == nil {
                    // The zero is a temporary backing value only. A read or
                    // final output requires all four lanes to be initialized.
                    variables[name] = Ref(slot: try literal(0).slot, width: 4)
                }
                guard let previous = variables[name], field.count == value.width else {
                    throw SceneDrawingError.unsupported("partial fragment initialization")
                }
                var mask = 0x3210
                var seen = Set<Int>()
                for (index, symbol) in field.enumerated() {
                    guard let lane = Self.channels.firstIndex(where: { $0.contains(symbol) }),
                          lane < previous.width, seen.insert(lane).inserted else {
                        throw SceneDrawingError.invalid("fragment destination channel")
                    }
                    mask = (mask & ~(15 << (lane * 4))) | ((index + 4) << (lane * 4))
                }
                if name == "gl_FragColor", writtenOutput.isEmpty, ["rgb", "xyz"].contains(field) {
                    // Alpha is still unavailable until the next store.
                    value = Ref(slot: value.slot, width: 4)
                } else {
                    value = try emit(.replace, previous.slot, value.slot, mask, width: previous.width)
                }
                if name == "gl_FragColor" { writtenOutput.formUnion(seen) }
            } else if name == "gl_FragColor" {
                writtenOutput = Set(0..<4)
            }
            let expected = declaredWidth ?? variables[name]?.width
            guard expected == nil || expected == value.width else {
                throw SceneDrawingError.invalid("fragment declaration width")
            }
            if isConstant { immutable.insert(name) }
            variables[name] = value
        }
        guard cursor == tokens.count, writtenOutput.count == 4,
              let output = variables["gl_FragColor"], output.width == 4 else {
            throw SceneDrawingError.invalid("fragment output")
        }
        guard libraries.isSubset(of: usedLibraries) else { throw SceneDrawingError.unsupported("unused fragment import") }
        if output.slot != steps.count - 1 { _ = try emit(.swizzle, output.slot, 0xe4, width: 4) }
    }

    private mutating func dimension(_ name: String, width: Int) throws -> Dimension? {
        switch (name, width) {
        case ("g_Screen", 3): return .screen
        case ("g_TexelSize", 2): return .texel
        case ("g_TexelSizeHalf", 2): return .halfTexel
        default:
            if let index = (0..<4).first(where: { "g_Texture\($0)Resolution" == name }) {
                guard width == 4 else { throw SceneDrawingError.invalid("sampler resolution") }
                requiredTextures.insert(index)
                return .texture(index)
            }
            return nil
        }
    }

    func instructions(time: Double, screen: CGSize, textures: [Int: CGSize]) -> [Step] {
        var result = steps
        // Reduce the shared vertex and fragment clock before conversion
        // so fractional seconds survive the editor's five-day rollover.
        let elapsed = Float(time.truncatingRemainder(dividingBy: 5 * 86_400))
        if let clockSlot { result[clockSlot].literal = SIMD4(repeating: elapsed) }
        for (slot, speed) in scrolls { result[slot].literal = speed * elapsed }
        for (slot, track) in uniforms {
            var value = SIMD4<Float>(track.at(time))
            if steps[slot].args.w == 1 { value = SIMD4(repeating: value.x) }
            result[slot].literal = value
        }
        let w = Float(screen.width), h = Float(screen.height)
        for (slot, dimension) in dimensions {
            switch dimension {
            case .screen: result[slot].literal = SIMD4(w, h, w / h, 0)
            case .texel: result[slot].literal = SIMD4(1 / w, 1 / h, 0, 0)
            case .halfTexel: result[slot].literal = SIMD4(0.5 / w, 0.5 / h, 0, 0)
            case let .texture(index):
                if let size = textures[index] {
                    let x = Float(size.width), y = Float(size.height)
                    result[slot].literal = SIMD4(x, y, x, y)
                }
            }
        }
        return result
    }

    private func vectorWidth(_ name: String) throws -> Int {
        switch name {
        case "float": return 1
        case "vec2": return 2
        case "vec3": return 3
        case "vec4": return 4
        default: throw SceneDrawingError.unsupported("fragment type \(name)")
        }
    }

    private mutating func take(_ token: String) -> Bool {
        guard look == token else { return false }
        cursor += 1
        return true
    }

    private mutating func require(_ token: String) throws {
        guard take(token) else { throw SceneDrawingError.invalid("fragment syntax, expected \(token)") }
    }

    private mutating func next() throws -> String {
        guard !look.isEmpty else { throw SceneDrawingError.invalid("incomplete fragment") }
        defer { cursor += 1 }
        return look
    }

    private mutating func emit(_ op: Op, _ a: Int = 0, _ b: Int = 0, _ c: Int = 0,
                               width: Int, literal: Float = 0) throws -> Ref {
        guard steps.count < 64 else { throw SceneDrawingError.budget("fragment operations") }
        var values = SIMD4<Float>(repeating: literal)
        func operand(_ slot: Int, _ lane: Int) -> UInt32 {
            guard slot < 0 else { return UInt32(slot) }
            values[lane] = literals[-slot - 1]
            return UInt32.max
        }
        let args = SIMD4(op.rawValue, operand(a, 0), operand(b, 1), operand(op == .constant ? width : c, 2))
        steps.append(Step(args: args, literal: values))
        return Ref(slot: steps.count - 1, width: width)
    }

    private mutating func literal(_ number: Float) throws -> Ref {
        // Make room for the linked layout within the same 64-step limit.
        // Match the kernel's register range for an inlined constant.
        guard linked else { return try emit(.constant, width: 1, literal: number) }
        let number = min(65_504, max(-65_504, number))
        if let index = literals.firstIndex(of: number) { return Ref(slot: -index - 1, width: 1) }
        guard literals.count < 64 else { throw SceneDrawingError.budget("fragment literals") }
        literals.append(number)
        return Ref(slot: -literals.count, width: 1)
    }

    private mutating func binary(_ token: String, _ a: Ref, _ b: Ref) throws -> Ref {
        let mapping: [String: Op] = ["+": .add, "-": .subtract, "*": .multiply, "/": .divide]
        guard let op = mapping[token], a.width == b.width || a.width == 1 || b.width == 1 else {
            throw SceneDrawingError.invalid("fragment operand widths")
        }
        return try emit(op, a.slot, b.slot, width: max(a.width, b.width))
    }

    private static let channels = ["xrs", "ygt", "zbp", "waq"]

    private mutating func swizzle(_ value: Ref, _ field: String) throws -> Ref {
        guard (1...4).contains(field.count) else { throw SceneDrawingError.invalid("fragment channels") }
        var pattern = 0
        for (offset, symbol) in field.enumerated() {
            guard let component = Self.channels.firstIndex(where: { $0.contains(symbol) }) else {
                throw SceneDrawingError.invalid("fragment channel")
            }
            if component >= value.width, steps.indices.contains(value.slot), steps[value.slot].args.x == Op.uv.rawValue {
                throw MissingVertexInput("fragment vertex texture channels")
            }
            guard component < value.width else { throw SceneDrawingError.invalid("fragment channel") }
            pattern |= component << (offset * 2)
        }
        if field.count == 1 {
            let slot = steps.indices.contains(value.slot) ? value.slot + ((pattern + 1) << 6) : value.slot
            return Ref(slot: slot, width: 1)
        }
        if pattern == (0xe4 & ((1 << (2 * field.count)) - 1)) {
            return Ref(slot: value.slot, width: field.count)
        }
        return try emit(.swizzle, value.slot, pattern, width: field.count)
    }

    private mutating func joined(_ left: Ref, _ right: Ref) throws -> Ref {
        guard left.width + right.width <= 4 else { throw SceneDrawingError.invalid("fragment vector size") }
        return try emit(.join, left.slot, right.slot, left.width, width: left.width + right.width)
    }

    private mutating func expression(_ minimum: Int = 0, depth: Int = 0) throws -> Ref {
        guard depth < 24 else { throw SceneDrawingError.budget("fragment expression nesting") }
        let token = try next()
        var value: Ref
        if token == "(" {
            value = try expression(depth: depth + 1)
            try require(")")
        } else if token == "-" {
            let argument = try expression(3, depth: depth + 1)
            let negate = try literal(-1)
            value = try binary("*", argument, negate)
        } else if token.first?.isNumber == true || token.first == "." {
            let raw = token.last?.lowercased() == "f" ? String(token.dropLast()) : token
            guard let number = Float(raw), abs(number) <= 1_000_000 else {
                throw SceneDrawingError.invalid("fragment constant")
            }
            value = try literal(number)
        } else if take("(") {
            value = try call(token, depth: depth + 1)
        } else if unbound.contains(token) {
            throw SceneDrawingError.unsupported("unbound uniform \(token)")
        } else if let width = vertexInputs[token] {
            throw MissingVertexInput(Self.vertexInputDiagnostic(token, width: width))
        } else if let elements = uniformArrays[token] {
            try require("[")
            guard let index = Int(try next()), elements.indices.contains(index) else {
                throw SceneDrawingError.invalid("fragment literal index")
            }
            try require("]")
            value = elements[index]
        } else if let variable = variables[token] {
            if token == "gl_FragColor" && writtenOutput.count != 4 {
                throw SceneDrawingError.invalid("incomplete fragment output read")
            }
            if packedUV.contains(token), look != "." {
                throw MissingVertexInput("fragment vertex texture channels")
            }
            value = variable
        } else if let literal = constants[token] {
            value = try emit(.constant, width: 1, literal: literal)
            variables[token] = value
        } else if token == "gl_FragCoord" {
            value = try emit(.pixel, width: 4)
            variables[token] = value
        } else if token == "g_Time" {
            value = try emit(.constant, width: 1)
            clockSlot = value.slot
            variables[token] = value
            usedLibraries.insert(.common)
        } else if let imported = try importedValue(token) {
            value = imported
            variables[token] = value
            immutable.insert(token)
        } else { throw SceneDrawingError.unsupported("fragment symbol \(token)") }
        while take(".") { value = try swizzle(value, next()) }
        while let priority = ["+": 1, "-": 1, "*": 2, "/": 2][look], priority >= minimum {
            let operation = try next()
            let right = try expression(priority + 1, depth: depth + 1)
            value = try binary(operation, value, right)
        }
        return value
    }

    /// A name is a diagnostic hint only. It cannot prove what a preceding
    /// vertex stage calculated or authorize an attribute substitution.
    private static func vertexInputDiagnostic(_ name: String, width: Int) -> String {
        let key = name.lowercased()
        let kind: String
        if key.contains("texcoord") || key.contains("uv") { kind = "texture coordinates" }
        else if key.contains("color") || key.contains("tint") { kind = "color" }
        else if key.contains("normal") { kind = "normal" }
        else if key.contains("tangent") { kind = "tangent" }
        else if key.contains("light") { kind = "lighting" }
        else if key.contains("pos") { kind = "position" }
        else if key.contains("eye") || key.contains("view") { kind = "view" }
        else { kind = "custom input" }
        return "fragment vertex \(kind) (\(width) components)"
    }

    private mutating func importedValue(_ name: String) throws -> Ref? {
        if libraries.contains(.common), let constant = [
            "M_PI": Float.pi, "M_PI_2": Float.pi / 2, "M_1_PI": 1 / Float.pi
        ][name] {
            usedLibraries.insert(.common)
            return try emit(.constant, width: 1, literal: constant)
        }
        guard libraries.contains(.fragment) else { return nil }
        let width = name == "g_Screen" ? 3 : (name.hasPrefix("g_TexelSize") ? 2 : 4)
        guard let value = try dimension(name, width: width) else { return nil }
        usedLibraries.insert(.fragment)
        let ref = try emit(.constant, width: width)
        dimensions[ref.slot] = value
        return ref
    }

    private mutating func call(_ name: String, depth: Int) throws -> Ref {
        if name == "ApplyBlending", libraries.contains(.blending) {
            // The blend selector is a bounded literal or numeric combination.
            // Never use a computed value or a dynamic register as an opcode.
            let selector = try next()
            let choice = Int(selector) ?? constants[selector].flatMap { Int(exactly: $0) }
            guard let choice, (0...32).contains(choice), variables[selector] == nil, !immutable.contains(selector),
                  samplers[selector] == nil else {
                throw SceneDrawingError.invalid("fragment blend mode")
            }
            try require(",")
            let base = try expression(depth: depth)
            try require(",")
            let top = try expression(depth: depth)
            try require(",")
            let opacity = try expression(depth: depth)
            try require(")")
            guard base.width == 3, top.width == 3, opacity.width == 1 else {
                throw SceneDrawingError.invalid("fragment blend arguments")
            }
            usedLibraries.insert(.blending)
            let blended = try emit(.blendRGB, base.slot, top.slot, choice, width: 3)
            let amount = try emit(.saturate, opacity.slot, width: 1)
            return try emit(.mix, base.slot, blended.slot, amount.slot, width: 3)
        }
        if ["texSample2D", "texture2D", "texture"].contains(name) {
            guard let sampler = try samplers[next()] else { throw SceneDrawingError.invalid("fragment sampler") }
            try require(",")
            let uv = try expression(depth: depth)
            guard uv.width == 2 else { throw SceneDrawingError.invalid("texture coordinates") }
            try require(")")
            requiredTextures.insert(sampler)
            if name == "texSample2D" { usedLibraries.insert(.fragment) }
            return try emit(.sample, uv.slot, sampler, width: 4)
        }
        var args: [Ref] = []
        repeat {
            guard args.count < 4 else { throw SceneDrawingError.invalid("fragment argument count") }
            args.append(try expression(depth: depth))
        } while take(",")
        try require(")")
        if name == "DecompressNormal", libraries.contains(.fragment) {
            guard args.count == 1, args[0].width == 4, steps.indices.contains(args[0].slot),
                  steps[args[0].slot].args.x == Op.sample.rawValue, steps[args[0].slot].args.z == 1 else {
                throw SceneDrawingError.unsupported("fragment normal map source")
            }
            usesNormalMap = true
            usedLibraries.insert(.fragment)
            return try emit(.unpackNormal, args[0].slot, width: 3)
        }
        // The numeric cast helpers can broadcast a scalar or take the
        // leading components of a wider argument. They never supply missing
        // vector channels or look up a definition outside the typed library.
        if libraries.contains(.common) || libraries.contains(.fragment),
           let width = ["CAST2": 2, "CAST3": 3, "CAST4": 4][name] {
            guard args.count == 1, args[0].width == 1 || args[0].width >= width else {
                throw SceneDrawingError.invalid("fragment cast")
            }
            usedLibraries.insert(libraries.contains(.common) ? .common : .fragment)
            return Ref(slot: args[0].slot, width: width)
        }
        if ["vec2", "vec3", "vec4"].contains(name) {
            let width = try vectorWidth(name)
            if args.count == 1 && args[0].width == 1 { return Ref(slot: args[0].slot, width: width) }
            if args.count == width && args.allSatisfy({ $0.width == 1 && $0.slot < 0 }) {
                let packed = try emit(.constant, width: width)
                for (lane, arg) in args.enumerated() { steps[packed.slot].literal[lane] = literals[-arg.slot - 1] }
                return packed
            }
            var result = args[0]
            for argument in args.dropFirst() { result = try joined(result, argument) }
            guard result.width == width else { throw SceneDrawingError.invalid("fragment constructor") }
            return result
        }
        let functions: [String: (Op, Int)] = [
            "sin": (.sin, 1), "cos": (.cos, 1), "fract": (.fract, 1), "abs": (.abs, 1), "floor": (.floor, 1),
            "min": (.min, 2), "max": (.max, 2), "pow": (.pow, 2), "dot": (.dot, 2), "length": (.length, 1),
            "mix": (.mix, 3), "lerp": (.mix, 3), "clamp": (.clamp, 3), "smoothstep": (.smoothstep, 3),
            "ceil": (.ceil, 1), "round": (.round, 1), "sign": (.sign, 1), "step": (.step, 2),
            "mod": (.mod, 2), "sqrt": (.sqrt, 1), "inversesqrt": (.inversesqrt, 1), "rsqrt": (.inversesqrt, 1),
            "exp": (.exp, 1), "exp2": (.exp2, 1), "log": (.log, 1), "log2": (.log2, 1),
            "saturate": (.saturate, 1), "normalize": (.normalize, 1), "distance": (.distance, 2),
            "cross": (.cross, 2), "reflect": (.reflect, 2), "tan": (.tan, 1),
            "asin": (.asin, 1), "acos": (.acos, 1), "atan": args.count == 2 ? (.atan2, 2) : (.atan, 1),
            "atan2": (.atan2, 2), "radians": (.radians, 1), "degrees": (.degrees, 1),
            "trunc": (.trunc, 1), "fmod": (.fmod, 2), "frac": (.fract, 1)
        ]
        guard let (op, count) = functions[name], count == args.count else {
            throw SceneDrawingError.unsupported("fragment function \(name)")
        }
        if ["lerp", "saturate", "frac", "rsqrt", "fmod"].contains(name) { usedLibraries.insert(.common) }
        let width = args.map(\.width).max() ?? 1
        guard args.allSatisfy({ $0.width == width || $0.width == 1 }) else {
            throw SceneDrawingError.invalid("fragment argument widths")
        }
        let reduction = [.dot, .length, .normalize, .distance, .reflect, .cross].contains(op)
        if reduction && (!args.allSatisfy({ $0.width == width }) || (op == .cross && width != 3)) {
            throw SceneDrawingError.invalid("fragment vector widths")
        }
        let scalar = op == .dot || op == .length || op == .distance
        return try emit(op, args[0].slot, count > 1 ? args[1].slot : 0,
                        reduction ? width : (count > 2 ? args[2].slot : 0), width: scalar ? 1 : width)
    }
}
