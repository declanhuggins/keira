// SPDX-License-Identifier: MIT

import Foundation

/// Values never reference arbitrary objects. A namespace names a fixed set of
/// fields and an audio handle contains only a resolution and side.
enum ScriptValue: Equatable {
    enum Namespace { case engine, input, math, weMath, weColor, weVector, date, user, changes, scene, layer, controls, vec3, shared, array, media, propertyAnimation }
    enum Channel: String { case left, right, average }

    case undefined
    case number(Double)
    case boolean(Bool)
    case text(String)
    case vector(Vector, Int)
    case cursor(ScriptCursor)
    case layer(Int)
    case textureAnimation(Int)
    case timerHandle(UInt64)
    case namespace(Namespace)
    case audio(Int)
    case bands(Int, Channel)
    case timestamp(epochMilliseconds: Double, localMilliseconds: Int, calendar: DateComponents)
    case labels([String])
    case samples([Double])
    case arguments([ScriptValue])

    static let invalid = SceneDrawingError.invalid("SceneScript value")

    static func component(_ field: String) -> Int? {
        switch field {
        case "x": 0
        case "y": 1
        case "z": 2
        case "w": 3
        default: nil
        }
    }

    static func property(_ string: String) -> Self {
        if string == "true" || string == "false" { return .boolean(string == "true") }
        if let number = Double(string), number.isFinite { return .number(number) }
        let parts = string.split(maxSplits: 4, whereSeparator: { $0.isWhitespace || $0 == "," })
        if (2...4).contains(parts.count),
           let result = try? components(string, field: "script property", default: .zero, count: parts.count) {
            return .vector(result, parts.count)
        }
        return .text(string)
    }

    static func size(_ size: CGSize) -> Self { .vector(Vector(size.width, size.height, 0, 0), 2) }

    var truthy: Bool {
        switch self {
        case .undefined: false
        case .number(let value): value != 0
        case .boolean(let value): value
        case .text(let value): !value.isEmpty
        default: true
        }
    }

    func string() throws -> String {
        switch self {
        case .text(let text): return text
        case .number(let value): return Int(exactly: value)?.description ?? String(value)
        case .boolean(let value): return value ? "true" : "false"
        default: throw Self.invalid
        }
    }

    func scalar() throws -> Double {
        switch self {
        case .number(let number): return number
        case .boolean(let value): return value ? 1 : 0
        default: throw Self.invalid
        }
    }

    func expanded(_ width: Int) throws -> Vector {
        if case .vector(let values, let count) = self {
            guard count == width else { throw Self.invalid }
            return values
        }
        return try Vector(repeating: scalar())
    }

    func checked() throws -> Self {
        switch self {
        case .number(let value):
            guard value.isFinite else { throw Self.invalid }
        case .vector(let values, let width):
            guard (0..<width).allSatisfy({ values[$0].isFinite }) else { throw Self.invalid }
        default: break
        }
        return self
    }

    func operation(_ op: String, _ rhs: Self) throws -> Self {
        if op == "+", concatenationText != nil || rhs.concatenationText != nil {
            let a = try concatenationText ?? string()
            let b = try rhs.concatenationText ?? rhs.string()
            guard a.utf8.count + b.utf8.count <= 4096 else { throw SceneDrawingError.budget("SceneScript text") }
            return .text(a + b)
        }
        if op == "==" || op == "!=" {
            let equal: Bool
            if isText != rhs.isText, let x = numericComparison, let y = rhs.numericComparison {
                equal = x == y
            } else { equal = self == rhs }
            return .boolean(op == "==" ? equal : !equal)
        }
        if op == "===" { return .boolean(self == rhs) }
        if op == "!==" { return .boolean(self != rhs) }
        if ["<", "<=", ">", ">="].contains(op), self == .undefined || rhs == .undefined {
            return .boolean(false)
        }
        let a = try scalar(), b = try rhs.scalar()
        switch op {
        case "+": return .number(a + b)
        case "-": return .number(a - b)
        case "*": return .number(a * b)
        case "/": return .number(a / b)
        case "%": return .number(a.truncatingRemainder(dividingBy: b))
        case "<": return .boolean(a < b)
        case ">": return .boolean(a > b)
        case "<=": return .boolean(a <= b)
        case ">=": return .boolean(a >= b)
        default: throw Self.invalid
        }
    }

    static func construct(_ method: SceneScriptProgram.Method, _ args: [Self]) throws -> Self {
        let width: Int
        switch method {
        case .Vec2: width = 2
        case .Vec3: width = 3
        case .Vec4: width = 4
        default: throw Self.invalid
        }
        guard args.count <= width else { throw Self.invalid }
        var result = Vector.zero
        if args.count == 1 {
            switch args[0] {
            case .vector(let value, let count):
                for i in 0..<min(count, width) { result[i] = value[i] }
            case .text(let string):
                guard string.utf8.count <= 512 else { throw Self.invalid }
                let fields = string.split(separator: " ", maxSplits: width)
                guard fields.count >= width else { throw Self.invalid }
                for i in 0..<width {
                    guard let value = Double(fields[i]), value.isFinite else { throw Self.invalid }
                    result[i] = value
                }
            default:
                result = try args[0].expanded(width)
            }
        } else {
            for (i, value) in args.enumerated() { result[i] = try value.scalar() }
        }
        return .vector(result, width)
    }

    static func math(_ method: SceneScriptProgram.Method, _ args: [Self]) throws -> Self {
        let values = try args.map { try $0.scalar() }
        guard let x = values.first else { throw Self.invalid }
        switch (method, values.count) {
        case (.sin, 1): return .number(sin(x))
        case (.cos, 1): return .number(cos(x))
        case (.tan, 1): return .number(tan(x))
        case (.asin, 1): return .number(asin(x))
        case (.acos, 1): return .number(acos(x))
        case (.atan, 1): return .number(atan(x))
        case (.atan2, 2): return .number(atan2(x, values[1]))
        case (.abs, 1): return .number(abs(x))
        case (.floor, 1): return .number(floor(x))
        case (.ceil, 1): return .number(ceil(x))
        case (.round, 1): return .number(floor(x + 0.5))
        case (.sqrt, 1): return .number(sqrt(x))
        case (.exp, 1): return .number(exp(x))
        case (.log, 1): return .number(log(x))
        case (.log2, 1): return .number(log2(x))
        case (.log10, 1): return .number(log10(x))
        case (.cbrt, 1): return .number(cbrt(x))
        case (.trunc, 1): return .number(x.rounded(.towardZero))
        case (.hypot, _): return .number(values.reduce(0) { hypot($0, $1) })
        case (.pow, 2): return .number(pow(x, values[1]))
        case (.sign, 1): return .number(x < 0 ? -1 : (x > 0 ? 1 : 0))
        case (.min, _): return .number(values.min() ?? x)
        case (.max, _): return .number(values.max() ?? x)
        default: throw Self.invalid
        }
    }
}

extension ScriptValue {
    // A clock can store its separator as a one-item literal string array.
    // Coerce it only for addition, keeping indexing and equality unchanged.
    private var concatenationText: String? {
        switch self {
        case .text(let text): return text
        case .labels(let labels) where labels.count == 1: return labels[0]
        default: return nil
        }
    }

    private var isText: Bool {
        if case .text = self { return true }
        return false
    }

    private var numericComparison: Double? {
        if case .text(let s) = self {
            guard s.utf8.count <= 64 else { return nil }
            let raw = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty { return 0 }
            if let n = Double(raw), n.isFinite { return n }
            return nil
        }
        return try? scalar()
    }

    /// Literal String.replace replaces the first match only. Expand
    /// JavaScript's non-capture substitutions without regular expressions.
    static func replace(_ string: String, _ args: [Self]) throws -> Self {
        guard args.count == 2, case .text(let search) = args[0] else { throw invalid }
        let match = search.isEmpty ? string.startIndex..<string.startIndex : string.range(of: search, options: .literal)
        guard let match else { return .text(string) }
        let replacement = try args[1] == .undefined ? "undefined" : args[1].string()
        let prefix = string[..<match.lowerBound], suffix = string[match.upperBound...]
        var result = Array(prefix.utf8)
        let limit = 4096 - suffix.utf8.count
        let bytes = Array(replacement.utf8)
        var i = 0
        while i < bytes.count {
            let next = bytes[i] == 36 && i + 1 < bytes.count ? bytes[i + 1] : 0
            let piece: Substring
            switch next {
            case 36: piece = "$"
            case 38: piece = string[match]
            case 39: piece = suffix
            case 96: piece = prefix
            default:
                guard result.count < limit else { throw SceneDrawingError.budget("SceneScript text") }
                result.append(bytes[i])
                i += 1
                continue
            }
            guard piece.utf8.count <= limit - result.count else { throw SceneDrawingError.budget("SceneScript text") }
            result.append(contentsOf: piece.utf8)
            i += 2
        }
        result.append(contentsOf: suffix.utf8)
        return .text(String(decoding: result, as: UTF8.self))
    }

    static func slice(_ string: String, _ args: [Self], allowNegative: Bool) throws -> Self {
        guard args.count <= 2, string.utf8.count <= 4096 else { throw Self.invalid }
        let text = string.utf16
        let count = text.count
        func position(_ index: Int, fallback: Int) throws -> Int {
            guard args.indices.contains(index) else { return fallback }
            let n = try args[index].scalar().rounded(.towardZero)
            let bounded = Int(max(Double(-count), min(Double(count), n)))
            return bounded < 0 ? (allowNegative ? count + bounded : 0) : bounded
        }
        var start = try position(0, fallback: 0)
        var end = try position(1, fallback: count)
        if end < start {
            if allowNegative { return .text("") }
            swap(&start, &end)
        }
        let lower = text.index(text.startIndex, offsetBy: start)
        let upper = text.index(text.startIndex, offsetBy: end)
        let result = String(decoding: text[lower..<upper], as: UTF16.self)
        guard result.utf8.count <= 4096 else { throw SceneDrawingError.budget("SceneScript text") }
        return .text(result)
    }
}
