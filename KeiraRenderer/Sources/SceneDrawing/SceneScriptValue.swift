// SPDX-License-Identifier: MIT

import Foundation

/// Values never reference arbitrary objects. A namespace names a fixed set of
/// fields and an audio handle contains only a resolution and side.
enum ScriptValue: Equatable {
    enum Namespace {
        case engine, input, math, weMath, weColor, weVector, date, user, changes, scene, layer, controls, vec3
        case shared, storage, array, media, propertyAnimation
    }
    enum Channel: String { case left, right, average }

    case undefined
    // Arithmetic on an uninitialized value compares like JavaScript NaN.
    // This sentinel has no scalar conversion and cannot reach a render track.
    case missingNumber
    case number(Double)
    case boolean(Bool)
    case text(String)
    case vector(Vector, Int)
    case cursor(ScriptCursor)
    case layer(Int)
    case particleAsset(String)
    case spawnedParticle(UInt64)
    case trackDetails(String, String)
    case effect(layer: Int, index: Int)
    case textureAnimation(Int)
    case layerTimeline(ScriptTimelineKey)
    case animationEvent(ScriptAnimationMarker)
    case timerHandle(UInt64)
    case namespace(Namespace)
    case audio(Int)
    case bands(Int, Channel)
    case timestamp(epochMilliseconds: Double, localMilliseconds: Int, calendar: DateComponents)
    case labels([String])
    case samples([Double])
    case history([ScriptValue])
    case window(Int)
    case infinity(negative: Bool)
    case transform([Double])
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
        case .undefined, .missingNumber: false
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
        switch op {
        case "&": return .number(Double(try int32() & rhs.int32()))
        case "|": return .number(Double(try int32() | rhs.int32()))
        case "^": return .number(Double(try int32() ^ rhs.int32()))
        case "-", "<", "<=", ">", ">=":
            if case .timestamp(let epoch, _, _) = self { return try Self.number(epoch).operation(op, rhs) }
            if case .timestamp(let epoch, _, _) = rhs { return try operation(op, .number(epoch)) }
        default: break
        }
        if self == .missingNumber || rhs == .missingNumber {
            switch op {
            case "!=", "!==": return .boolean(true)
            case "==", "===", "<", "<=", ">", ">=": return .boolean(false)
            default: return .missingNumber
            }
        }
        if op == "+", concatenationText != nil || rhs.concatenationText != nil {
            let a = try concatenationText ?? string()
            let b = try rhs.concatenationText ?? rhs.string()
            guard a.utf8.count + b.utf8.count <= 4096 else { throw SceneDrawingError.budget("SceneScript text") }
            return .text(a + b)
        }
        if op == "==" || op == "!=" {
            let equal: Bool
            if !(isText && rhs.isText), let x = numericComparison, let y = rhs.numericComparison {
                equal = x == y
            } else { equal = self == rhs }
            return .boolean(op == "==" ? equal : !equal)
        }
        if op == "===" { return .boolean(self == rhs) }
        if op == "!==" { return .boolean(self != rhs) }
        if self == .undefined || rhs == .undefined {
            switch op {
            case "<", "<=", ">", ">=": return .boolean(false)
            case "+", "-", "*", "/", "%": return .missingNumber
            default: throw Self.invalid
            }
        }
        if ["-", "*", "/", "%"].contains(op), isText || rhs.isText,
           let a = numericComparison, let b = rhs.numericComparison {
            return try Self.number(a).operation(op, .number(b))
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
        if width == 3, args.count == 2, case .vector(let xy, 2) = args[0] {
            return try .vector(Vector(xy.x, xy.y, args[1].scalar(), 0), 3)
        }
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
        if (method == .min || method == .max) && args.contains(.missingNumber) { return .missingNumber }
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
    /// Calendar constructors use the scene clock's zone. Resolve offsets at
    /// the target date so events on the other side of DST still match.
    static func date(_ args: [Self], zone: TimeZone) throws -> Self {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        if args.count == 1 {
            if case .text(let text) = args[0] {
                let bytes = Array(text.utf8)
                guard [10, 19, 20].contains(bytes.count), bytes[4] == 45, bytes[7] == 45 else { throw invalid }
                func digits(_ index: Int, _ length: Int = 2) throws -> Int {
                    var result = 0
                    for byte in bytes[index..<(index + length)] {
                        guard (48...57).contains(byte) else { throw invalid }
                        result = result * 10 + Int(byte - 48)
                    }
                    return result
                }
                let year = try digits(0, 4), month = try digits(5), day = try digits(8)
                guard year > 0, (1...12).contains(month), (1...31).contains(day) else { throw invalid }
                var fields = DateComponents(year: year, month: month, day: day)
                if bytes.count != 19 { calendar.timeZone = .gmt }
                if bytes.count >= 19 {
                    guard bytes[10] == 84, bytes[13] == 58, bytes[16] == 58,
                          bytes.count == 19 || bytes[19] == 90 else { throw invalid }
                    let hour = try digits(11), minute = try digits(14), second = try digits(17)
                    guard hour < 24, minute < 60, second < 60 else { throw invalid }
                    fields.hour = hour
                    fields.minute = minute
                    fields.second = second
                }
                guard let instant = calendar.date(from: fields) else { throw invalid }
                return try timestamp(instant.timeIntervalSince1970 * 1000, zone: zone)
            }
            return try timestamp(args[0].scalar().rounded(.towardZero), zone: zone)
        }
        guard (2...7).contains(args.count) else { throw invalid }
        var fields = [0, 0, 1, 0, 0, 0, 0]
        for (index, value) in args.enumerated() {
            guard let n = try Int(exactly: value.scalar().rounded(.towardZero)), (-100_000...100_000).contains(n)
            else { throw invalid }
            fields[index] = n
        }
        if (0...99).contains(fields[0]) { fields[0] += 1900 }
        guard (1...9999).contains(fields[0]) else { throw invalid }
        let components = DateComponents(year: fields[0], month: fields[1] + 1, day: fields[2],
                                        hour: fields[3], minute: fields[4], second: fields[5])
        guard let date = calendar.date(from: components) else { throw invalid }
        return try timestamp(date.timeIntervalSince1970 * 1000 + Double(fields[6]), zone: zone)
    }

    private static func timestamp(_ epoch: Double, zone: TimeZone) throws -> Self {
        // Restrict calendar input to representable whole milliseconds in
        // years 0001...9999. Normalize negative remainders before midnight.
        guard (-62_135_596_800_000..<253_402_300_800_000).contains(epoch),
              let ms = Int(exactly: epoch) else { throw invalid }
        let instant = Date(timeIntervalSince1970: epoch / 1000)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day, .weekday], from: instant)
        let local = ms + zone.secondsFromGMT(for: instant) * 1000
        return .timestamp(epochMilliseconds: epoch, localMilliseconds: (local % 86_400_000 + 86_400_000) % 86_400_000,
                          calendar: parts)
    }

    func replacingUTCYear(_ year: Double, zone: TimeZone) throws -> Self {
        guard case .timestamp(let epoch, _, _) = self, let value = Int(exactly: year), (1...9999).contains(value)
        else { throw Self.invalid }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let instant = Date(timeIntervalSince1970: epoch / 1000)
        var day = calendar.dateComponents([.month, .day], from: instant)
        day.year = value
        guard let midnight = calendar.date(from: day) else { throw Self.invalid }
        let time = epoch - floor(epoch / 86_400_000) * 86_400_000
        return try Self.timestamp(midnight.timeIntervalSince1970 * 1000 + time, zone: zone)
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

    /// JS bitwise operators truncate and wrap to 32 bits. Reduce before
    /// converting so even the largest finite scene number stays in range.
    private func int32() throws -> Int32 {
        switch self {
        case .undefined, .missingNumber: return 0
        case .number, .boolean, .text:
            guard let n = numericComparison, n.isFinite else { return 0 }
            return Int32(truncatingIfNeeded: Int64(n.truncatingRemainder(dividingBy: 4_294_967_296)))
        default: throw Self.invalid
        }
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

extension ScriptValue {
    func asNumber() throws -> Self {
        switch self {
        case .undefined, .missingNumber: return .missingNumber
        case .text(let value):
            let input = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if input.isEmpty { return .number(0) }
            guard let n = Double(input), n.isFinite else { return .missingNumber }
            return .number(n)
        default: return .number(try scalar())
        }
    }
}
