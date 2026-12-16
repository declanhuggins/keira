import Foundation

/// Bounded, read-only subset of the browser's property conditions. No script,
/// assignment, function calls or general object/member access.
enum WallpaperPropertyDisplayCondition {
    static func isVisible(_ expression: String?, values: [String: JSONValue]) -> Bool {
        guard let expression, expression.utf8.count <= 4096 else { return true }
        var parser = Parser(rest: expression[...], values: values)
        do {
            let result = try parser.expression(depth: 0)
            guard parser.rest.allSatisfy(\.isWhitespace) else { return true }
            return truth(result)
        } catch {
            // Unknown syntax must not make settings permanently inaccessible.
            return true
        }
    }

    private enum Failure: Error { case unsupported }

    private static func truth(_ value: JSONValue?) -> Bool {
        guard let value else { return false }
        return switch value {
        case .bool(let flag): flag
        case .number(let number): number != 0 && !number.isNaN
        case .string(let text): !text.isEmpty
        case .null: false
        case .array, .object: true
        }
    }

    private static func number(_ value: JSONValue) -> Double {
        switch value {
        case .bool(let flag): return flag ? 1 : 0
        case .number(let number): return number
        case .string(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? 0 : Double(trimmed) ?? .nan
        case .null: return 0
        default: return .nan
        }
    }

    private static func compare(_ lhs: JSONValue?, _ op: String, _ rhs: JSONValue?) -> Bool {
        // A missing reference evaluates to undefined. It participates in
        // boolean logic and compares loosely, but not strictly, equal to null.
        guard let lhs, let rhs else {
            let equal = (lhs ?? .null) == (rhs ?? .null)
            switch op {
            case "==": return equal
            case "!=": return !equal
            case "===": return lhs == rhs
            case "!==": return lhs != rhs
            default: return false
            }
        }
        switch op {
        case "===", "!==", "==", "!=":
            var equal = lhs == rhs
            if !equal, op.count == 2, lhs != .null, rhs != .null {
                // Only unlike types coerce. Two strings always compare as strings.
                if case .string = lhs, case .string = rhs { return op == "!=" }
                equal = number(lhs) == number(rhs)
            }
            return op.first == "!" ? !equal : equal
        default:
            let a = op.first == "<" ? lhs : rhs
            let b = op.first == "<" ? rhs : lhs
            if case .string(let x) = a, case .string(let y) = b {
                return x.utf16.lexicographicallyPrecedes(y.utf16) || (op.count == 2 && x == y)
            }
            return op.count == 2 ? number(a) <= number(b) : number(a) < number(b)
        }
    }

    private struct Parser {
        var rest: Substring
        let values: [String: JSONValue]
        var remaining = 256

        mutating func consume(_ token: String) -> Bool {
            rest = rest.drop(while: \.isWhitespace)
            guard rest.hasPrefix(token) else { return false }
            rest.removeFirst(token.count)
            return true
        }

        mutating func expression(depth: Int) throws -> JSONValue? {
            var result = try conjunction(depth)
            while consume("||") {
                let next = try conjunction(depth)
                if !truth(result) { result = next }
            }
            return result
        }

        mutating func conjunction(_ depth: Int) throws -> JSONValue? {
            var result = try comparison(depth)
            while consume("&&") {
                let next = try comparison(depth)
                if truth(result) { result = next }
            }
            return result
        }

        mutating func comparison(_ depth: Int) throws -> JSONValue? {
            let left = try operand(depth)
            for op in ["!==", "===", "!=", "==", "<=", ">=", "<", ">"] where consume(op) {
                return .bool(compare(left, op, try operand(depth)))
            }
            return left
        }

        mutating func operand(_ depth: Int) throws -> JSONValue? {
            guard depth <= 32, remaining > 0 else { throw Failure.unsupported }
            remaining -= 1
            if consume("!") { return .bool(!truth(try operand(depth + 1))) }
            if consume("(") {
                let nested = try expression(depth: depth + 1)
                guard consume(")") else { throw Failure.unsupported }
                return nested
            }
            if let quote = rest.first, quote == "\"" || quote == "'" {
                rest.removeFirst()
                var text = ""
                while let c = rest.popFirst() {
                    if c == quote { return .string(text) }
                    if c == "\\" {
                        guard let escaped = rest.popFirst(), escaped == quote || escaped == "\\" else {
                            throw Failure.unsupported
                        }
                        text.append(escaped)
                    } else { text.append(c) }
                }
                throw Failure.unsupported
            }
            let token = rest.prefix { $0.isLetter || $0.isNumber || "_$.-+".contains($0) }
            guard !token.isEmpty else { throw Failure.unsupported }
            rest = rest[token.endIndex...]
            switch token {
            case "true": return .bool(true)
            case "false": return .bool(false)
            case "null": return .null
            default:
                if let n = Double(token), n.isFinite { return .number(n) }
                guard token.hasSuffix(".value") else { throw Failure.unsupported }
                let key = token.dropLast(6)
                guard !key.isEmpty, key.allSatisfy({ $0.isLetter || $0.isNumber || "_$".contains($0) })
                else { throw Failure.unsupported }
                return values[String(key)]
            }
        }
    }
}
