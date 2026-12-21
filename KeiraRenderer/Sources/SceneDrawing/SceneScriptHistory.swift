// SPDX-License-Identifier: MIT

import Foundation

/// Numeric table literals in audio analyzers are flat rows of numbers
/// or empty queues. Only data fitting a single bounded token is accepted.
enum ScriptHistoryLiteral {
    static func end(in bytes: [UInt8], at start: Int) throws -> Int? {
        let end = min(bytes.count, start + 256)
        var i = start + 1
        while i < end, bytes[i] == 32 || (9...13).contains(bytes[i]) { i += 1 }
        guard i < end, (48...57).contains(bytes[i]) || [45, 46, 91].contains(bytes[i]) else { return nil }
        var depth = 1
        while i < end {
            let c = bytes[i]
            if c == 91 { depth += 1 }
            if c == 93 { depth -= 1 }
            guard depth <= 2 else { throw SceneDrawingError.unsupported(SceneScriptProgram.unsupportedArray) }
            i += 1
            if depth == 0 {
                _ = try value(String(decoding: bytes[start..<i], as: UTF8.self))
                return i
            }
        }
        throw SceneDrawingError.budget("SceneScript tokens")
    }

    static func value(_ token: String) throws -> ScriptValue {
        let fields = token.dropFirst().dropLast().split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count <= 64 else { throw SceneDrawingError.budget("SceneScript numeric array") }
        var entries = [ScriptValue]()
        for field in fields {
            let item = field.trimmingCharacters(in: .whitespacesAndNewlines)
            if item == "[]" {
                entries.append(.samples([]))
            } else if let n = Double(item), n.isFinite, item.utf8.allSatisfy({ "0123456789.eE+-".utf8.contains($0) }) {
                entries.append(.number(n))
            } else {
                throw SceneDrawingError.unsupported(SceneScriptProgram.unsupportedArray)
            }
        }
        return .history(entries)
    }
}

/// Compile side-effect-free numeric reductions by their local dataflow.
/// Every local, loop test and parameter must match. Other functions keep
/// the normal statement interpreter and its loop and instruction limits.
enum ScriptHistoryReduction {
    typealias Program = SceneScriptProgram
    case meanExcludingZero
    case peakExcludingIndex

    init?(_ helper: Program.Handler) {
        let body = helper.body
        guard helper.rest == nil, let input = helper.parameters.first,
              body.count == 5 || body.count == 3,
              case .declare(let total, .literal(.number(0)), let kind) = body[0], kind != .constant,
              case .countedLoop(let index, _, .literal(.number(0)), let condition, 1, let loop) = body[body.count == 5 ? 2 : 1],
              case .binary("<", .variable(index), .member(.variable(input), "length")) = condition,
              loop.count == 1, case .branch(let test, let yes, let no) = loop[0], no.isEmpty,
              case .result(.variable(total)) = body.last else { return nil }
        func isSample(_ expression: Program.Expression) -> Bool {
            if case .index(.variable(input), .variable(index)) = expression { return true }
            return false
        }
        if body.count == 5 {
            guard helper.parameters.count == 1,
                  case .declare(let count, .literal(.number(0)), let countKind) = body[1], countKind != .constant,
                  Set([input, index, total, count]).count == 4,
                  case .binary("!=", let sample, .literal(.number(0))) = test, isSample(sample),
                  yes.count == 2, case .assign(total, nil, "+=", let item) = yes[0], isSample(item),
                  case .assign(count, nil, "++", .literal(.number(1))) = yes[1],
                  case .assign(total, nil, "/=", .variable(count)) = body[3] else { return nil }
            self = .meanExcludingZero
        } else {
            guard helper.parameters.count == 2, Set(helper.parameters + [index, total]).count == 4,
                  case .binary("&&", .binary("<", .variable(total), let item), let exclusion) = test, isSample(item),
                  case .binary("!=", .variable(index), .variable(helper.parameters[1])) = exclusion,
                  yes.count == 1, case .assign(total, nil, "=", let sample) = yes[0], isSample(sample) else { return nil }
            self = .peakExcludingIndex
        }
    }

    /// A prepend followed by a single conditional eviction defines a
    /// streaming window. The limit expression must have no side effects.
    static func combineWindows(_ statements: [Program.Statement]) -> [Program.Statement] {
        func scalar(_ value: Program.Expression) -> Bool {
            switch value {
            case .variable, .literal(.number): return true
            case .binary("*", let a, let b): return scalar(a) && scalar(b)
            default: return false
            }
        }
        var result = [Program.Statement]()
        for statement in statements {
            if case .editHistory(let name, let row, let item?, nil) = result.last,
               case .branch(let test, let yes, let no) = statement, no.isEmpty, yes.count == 1,
               case .editHistory(name, row, nil, nil) = yes[0],
               case .binary(">", .member(.index(.variable(name), .variable(row)), "length"), let limit) = test,
               scalar(limit) {
                result[result.count - 1] = .editHistory(name, index: row, prepend: item, limit: limit)
            } else {
                result.append(statement)
            }
        }
        return result
    }
}

/// A time-derived running mean can span more than 64 frames. Keep its
/// private FIFO in a bounded native ring. Only the newest 64 samples can
/// be indexed by scripts. Value semantics preserve rejected-frame rollback.
struct ScriptHistoryWindows {
    struct Window {
        private var data = [Double]()
        private var oldest = 0
        private var sum = 0.0
        private var nonzero = 0
        var count: Int { data.count }
        var mean: ScriptValue { nonzero == 0 ? .missingNumber : .number(sum / Double(nonzero)) }

        func sample(_ index: Int) throws -> ScriptValue {
            guard (0..<64).contains(index) else { throw SceneDrawingError.budget("SceneScript numeric array") }
            guard index < count else { return .undefined }
            return .number(data[(oldest + count - 1 - index) % count])
        }

        mutating func prepend(_ sample: Double, evict: Bool) throws {
            if evict {
                guard !data.isEmpty else { return }
                let previous = data[oldest]
                if previous != 0 {
                    nonzero -= 1
                    sum = nonzero == 0 ? 0 : sum - previous
                }
                data[oldest] = sample
                oldest = (oldest + 1) % count
            } else if oldest == 0 {
                data.append(sample)
            } else {
                data.insert(sample, at: oldest)
                oldest += 1
            }
            if sample != 0 {
                nonzero += 1
                sum += sample
                guard sum.isFinite else { throw ScriptValue.invalid }
            }
        }
    }

    private var rows = [Window]()
    private var samples = 0
    subscript(_ id: Int) -> Window { rows[id] }

    mutating func insert(_ sample: Double, limit: Double, row: ScriptValue) throws -> ScriptValue {
        let id: Int
        switch row {
        case .window(let index): id = index
        case .samples(let values) where values.isEmpty:
            guard rows.count < 64 else { throw SceneDrawingError.budget("SceneScript history rows") }
            id = rows.count
            rows.append(Window())
        default: throw ScriptValue.invalid
        }
        let count = rows[id].count
        let evict = Double(count + 1) > limit
        if !evict {
            guard count < 2048, samples < 32_768 else { throw SceneDrawingError.budget("SceneScript history") }
            samples += 1
        }
        try rows[id].prepend(sample, evict: evict)
        return .window(id)
    }
}

extension ScriptHistoryReduction {
    func evaluate(_ args: [ScriptValue], windows: ScriptHistoryWindows,
                  budget: ScriptBudget) throws -> ScriptValue? {
        try budget.step()
        switch (self, args[0]) {
        case (.meanExcludingZero, .window(let id)): return windows[id].mean
        case (.meanExcludingZero, .samples(let values)):
            var total = 0.0, count = 0
            for value in values {
                try budget.step()
                if value != 0 { total += value; count += 1 }
            }
            return try count == 0 ? .missingNumber : ScriptValue.number(total / Double(count)).checked()
        case (.peakExcludingIndex, .history(let values)) where args.count == 2:
            guard case .number(let excluded) = args[1] else { return nil }
            var peak = 0.0
            for (i, value) in values.enumerated() {
                try budget.step()
                if Double(i) == excluded || value == .undefined { continue }
                peak = max(peak, try value.historyScalar())
            }
            return .number(peak)
        default: return nil
        }
    }
}

extension ScriptValue {
    /// An empty numeric row coerces to zero in comparisons. Equal consecutive
    /// wall-clock samples produce an infinite instantaneous rate. Keep this
    /// marker private to history arithmetic; it can never reach a track.
    func historyScalar() throws -> Double {
        switch self {
        case .samples(let values) where values.isEmpty: return 0
        case .infinity(let negative): return negative ? -.infinity : .infinity
        default: return try scalar()
        }
    }

    func historyOperation(_ op: String, _ other: Self) throws -> Self {
        switch (self, other) {
        case (.samples(let values), _) where values.isEmpty && ["<", "<=", ">", ">="].contains(op):
            return try Self.number(0).operation(op, other)
        case (_, .samples(let values)) where values.isEmpty && ["<", "<=", ">", ">="].contains(op):
            return try operation(op, .number(0))
        case (.infinity, _), (_, .infinity): break
        case (.number, .number(0)) where op == "/": break
        default: return try operation(op, other).checked()
        }
        do {
            let a = try historyScalar(), b = try other.historyScalar()
            let result: Double
            switch op {
            case "*": result = a * b
            case "/": result = a / b
            case ">": return .boolean(a > b)
            case "<": return .boolean(a < b)
            case ">=": return .boolean(a >= b)
            case "<=": return .boolean(a <= b)
            default: return try operation(op, other).checked()
            }
            if result.isInfinite { return .infinity(negative: result.sign == .minus) }
            return result.isNaN ? .missingNumber : .number(result)
        }
    }

    /// parseInt consumes a prefix and ignores any trailing non-digits.
    static func parseInteger(_ args: [Self]) throws -> Self {
        guard let first = args.first else { throw invalid }
        if first == .undefined || first == .missingNumber { return .missingNumber }
        let text = try first.string()
        guard text.utf8.count <= 4096 else { throw SceneDrawingError.budget("SceneScript text") }
        var radix = 0
        if args.count == 2, args[1] != .undefined {
            guard let base = try Int(exactly: args[1].scalar().rounded(.towardZero)),
                  base == 0 || (2...36).contains(base) else { return .missingNumber }
            radix = base
        }
        var bytes = text.trimmingCharacters(in: .whitespacesAndNewlines).utf8[...]
        let negative = bytes.first == 45
        if negative || bytes.first == 43 { bytes = bytes.dropFirst() }
        if radix == 0 || radix == 16, bytes.starts(with: [48, 120]) || bytes.starts(with: [48, 88]) {
            bytes = bytes.dropFirst(2)
            radix = 16
        }
        if radix == 0 { radix = 10 }
        var number = 0.0, found = false
        for b in bytes {
            let digit: Int
            switch b {
            case 48...57: digit = Int(b) - 48
            case 65...90: digit = Int(b) - 55
            case 97...122: digit = Int(b) - 87
            default: digit = 36
            }
            guard digit < radix else { break }
            found = true
            number = number * Double(radix) + Double(digit)
            guard number.isFinite else { throw invalid }
        }
        return found ? .number(negative ? -number : number) : .missingNumber
    }
}
