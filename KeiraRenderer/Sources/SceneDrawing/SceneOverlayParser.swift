// SPDX-License-Identifier: MIT

import Foundation

/// A bounded expression language for multi-function scene controllers.
/// All operations are data for the interpreter, including constructors.
struct OverlayProgram {
    let globals: [Stmt]
    let functions: [String: Function]
    let sharedNames: Set<String>

    struct Function {
        let parameters: [String]
        let body: [Stmt]
    }

    indirect enum Expr {
        case number(Double), text(String), boolean(Bool), missing, name(String)
        case list([Expr]), object([String: Expr]), member(Expr, String), index(Expr, Expr)
        case call(Expr, [Expr]), unary(String, Expr), binary(String, Expr, Expr)
        case choice(Expr, Expr, Expr), assign(Expr, String, Expr), postfix(Expr, String)
    }

    indirect enum Stmt {
        case declare(String, Expr?), expression(Expr), branch(Expr, [Stmt], [Stmt])
        case loop([Stmt], Expr?, Expr?, [Stmt]), selection(Expr, [(Expr?, [Stmt])])
        case result(Expr?), stop, skip
    }

    init(_ source: String) throws {
        var parser = try OverlayParser(source)
        globals = try parser.parse()
        functions = parser.functions
        sharedNames = parser.sharedNames
    }
}

private struct OverlayParser {
    typealias Expr = OverlayProgram.Expr
    typealias Stmt = OverlayProgram.Stmt

    private struct Token {
        let text: String
        let literal: String?
        let offset: Int
        let newLine: Bool
    }

    private static let syntax = SceneDrawingError.unsupported("SceneScript controller syntax")
    private static let limit = SceneDrawingError.budget("SceneScript controller")
    private let tokens: [Token]
    private var position = 0
    private var token: String { tokens[position].text }
    private var current = ""
    private var calls = [String: Set<String>]()
    private(set) var functions = [String: OverlayProgram.Function]()
    private(set) var sharedNames = Set<String>()
    private var loops = 0
    private var selections = 0
    private var nodes = 0

    private static func letter(_ b: UInt8) -> Bool {
        (65...90).contains(b) || (97...122).contains(b) || b == 95 || b == 36
    }

    init(_ source: String) throws {
        guard source.utf8.count <= 65_536 else { throw Self.limit }
        let bytes = Array(source.utf8)
        var result = [Token](), i = 0, newLine = false
        func peek(_ n: Int = 0) -> UInt8 { i + n < bytes.count ? bytes[i + n] : 0 }
        func digit(_ b: UInt8) -> Bool { (48...57).contains(b) }
        func string(_ start: Int) -> String { String(decoding: bytes[start..<i], as: UTF8.self) }
        let pairs: Set<String> = ["++", "--", "+=", "-=", "*=", "/=", "==", "!=", "<=", ">=", "&&", "||"]
        while i < bytes.count {
            let start = i, b = bytes[i]
            if b == 32 || (9...13).contains(b) {
                if b == 10 || b == 13 { newLine = true }
                i += 1
                continue
            }
            if b == 47 && peek(1) == 47 {
                i += 2
                while i < bytes.count && peek() != 10 && peek() != 13 { i += 1 }
                continue
            }
            if b == 47 && peek(1) == 42 {
                i += 2
                while i < bytes.count && !(peek() == 42 && peek(1) == 47) {
                    if peek() == 10 || peek() == 13 { newLine = true }
                    i += 1
                }
                guard i < bytes.count else { throw Self.syntax }
                i += 2
                continue
            }
            guard result.count < 16_384 else { throw Self.limit }
            var literal: String?
            if Self.letter(b) {
                repeat { i += 1 } while Self.letter(peek()) || digit(peek())
            } else if digit(b) || (b == 46 && digit(peek(1))) {
                while digit(peek()) { i += 1 }
                if peek() == 46 {
                    i += 1
                    while digit(peek()) { i += 1 }
                }
                if peek() == 69 || peek() == 101 {
                    i += 1
                    if peek() == 43 || peek() == 45 { i += 1 }
                    guard digit(peek()) else { throw Self.syntax }
                    while digit(peek()) { i += 1 }
                }
            } else if b == 34 || b == 39 {
                i += 1
                var value = [UInt8]()
                while i < bytes.count && peek() != b {
                    guard peek() >= 32 else { throw Self.syntax }
                    if peek() == 92 {
                        i += 1
                        switch peek() {
                        case 110: value.append(10)
                        case 114: value.append(13)
                        case 116: value.append(9)
                        case 34, 39, 92, 47: value.append(peek())
                        default: throw Self.syntax
                        }
                    } else {
                        value.append(peek())
                    }
                    i += 1
                }
                guard i < bytes.count else { throw Self.syntax }
                i += 1
                literal = String(decoding: value, as: UTF8.self)
            } else if b == 47, result.count >= 3, result.last?.text == "(",
                      result[result.count - 2].text == "replace", result[result.count - 3].text == "." {
                // A media metadata filter may supply an opaque pattern.
                // This token is text and is never compiled as a regular expression.
                i += 1
                while i < bytes.count && peek() != 47 {
                    if peek() == 92 { i += 1 }
                    guard peek() >= 32 else { throw Self.syntax }
                    i += 1
                }
                guard i < bytes.count else { throw Self.syntax }
                i += 1
                while Self.letter(peek()) { i += 1 }
                literal = string(start)
            } else {
                guard "()[]{}.,;:?!+-*/%<>=&|".utf8.contains(b) else { throw Self.syntax }
                i += 1
                if i < bytes.count, pairs.contains(String(decoding: bytes[start...i], as: UTF8.self)) { i += 1 }
            }
            guard i - start <= 256 else { throw Self.limit }
            result.append(Token(text: string(start), literal: literal, offset: start, newLine: newLine))
            newLine = false
        }
        result.append(Token(text: "", literal: nil, offset: i, newLine: true))
        tokens = result
    }

    private mutating func take(_ text: String) -> Bool {
        guard token == text else { return false }
        position += 1
        return true
    }

    private mutating func expect(_ text: String) throws {
        guard take(text) else { throw Self.syntax }
    }

    private mutating func identifier() throws -> String {
        guard let b = token.utf8.first, Self.letter(b),
              !["eval", "Function", "constructor", "__proto__", "prototype", "import", "require"].contains(token)
        else { throw Self.syntax }
        defer { position += 1 }
        return token
    }

    private mutating func end() throws {
        guard take(";") || token == "}" || tokens[position].newLine else { throw Self.syntax }
    }

    mutating func parse() throws -> [Stmt] {
        if tokens[position].literal == "use strict" {
            position += 1
            try end()
        }
        var globals = [Stmt]()
        while !token.isEmpty {
            if take(";") { continue }
            _ = take("export")
            if token == "function" {
                try function(depth: 0)
            } else {
                globals += try declarations()
                try end()
                guard globals.count <= 128 else { throw Self.limit }
            }
        }
        // Resolve all helper calls, including calls from global initializers.
        // A cycle or an unknown name leaves a nonempty dependency set.
        var remaining = Set(functions.keys).union([""])
        for _ in 0..<16 where !remaining.isEmpty {
            let ready = remaining.filter { (calls[$0] ?? []).isEmpty }
            guard !ready.isEmpty else { throw Self.syntax }
            remaining.subtract(ready)
            for name in remaining { calls[name]?.subtract(ready) }
        }
        guard remaining.isEmpty else { throw Self.limit }
        return globals
    }

    private mutating func function(depth: Int) throws {
        guard depth <= 4 else { throw Self.limit }
        let start = position, parent = current
        try expect("function")
        current = try identifier()
        try expect("(")
        var names = [String](), body = [Stmt]()
        if token != ")" {
            repeat {
                let name = try identifier()
                guard names.count < 12, !names.contains(name) else { throw Self.syntax }
                names.append(name)
                if take("=") {
                    let fallback = try expression()
                    body.append(.branch(.binary("==", .name(name), .missing),
                                        [.expression(.assign(.name(name), "=", fallback))], []))
                }
            } while take(",")
        }
        try expect(")")
        try expect("{")
        while !take("}") {
            if token == "function" {
                try function(depth: depth + 1)
            } else {
                body += try statement(depth: 0)
            }
        }
        guard functions.count < 64, position - start <= 2048,
              tokens[position - 1].offset - tokens[start].offset < 16_384 else { throw Self.limit }
        guard functions[current] == nil else { throw Self.syntax }
        functions[current] = .init(parameters: names, body: body)
        current = parent
    }

    private mutating func declarations() throws -> [Stmt] {
        let constant = take("const")
        guard constant || take("var") || take("let") else { throw Self.syntax }
        var values = [Stmt]()
        repeat {
            let name = try identifier()
            let value = take("=") ? try expression() : nil
            guard !constant || value != nil else { throw Self.syntax }
            values.append(.declare(name, value))
        } while take(",")
        return values
    }

    private mutating func statement(depth: Int) throws -> [Stmt] {
        guard depth < 16 else { throw Self.limit }
        if take(";") { return [] }
        if take("{") {
            var body = [Stmt]()
            while !take("}") { body += try statement(depth: depth + 1) }
            return body
        }
        if take("if") {
            try expect("(")
            let condition = try expression()
            try expect(")")
            let yes = try statement(depth: depth + 1)
            let no = take("else") ? try statement(depth: depth + 1) : []
            return [.branch(condition, yes, no)]
        }
        if take("for") {
            try expect("(")
            let start: [Stmt]
            if token == "var" || token == "let" { start = try declarations() }
            else { start = [.expression(try expression())] }
            try expect(";")
            let test = try expression()
            try expect(";")
            let step = try expression()
            try expect(")")
            guard start.count == 1, case .postfix(.name(let counter), let change) = step,
                  case .binary(let comparison, .name(counter), _) = test,
                  (change == "++" ? ["<", "<="] : [">", ">="]).contains(comparison) else { throw Self.syntax }
            switch start[0] {
            case .declare(counter, .some), .expression(.assign(.name(counter), "=", _)): break
            default: throw Self.syntax
            }
            loops += 1
            let body = try statement(depth: depth + 1)
            loops -= 1
            return [.loop(start, test, step, body)]
        }
        if take("switch") {
            try expect("(")
            let value = try expression()
            try expect(")")
            try expect("{")
            var branches = [(Expr?, [Stmt])](), seenDefault = false
            selections += 1
            while !take("}") {
                guard branches.count < 64 else { throw Self.limit }
                let key: Expr?
                if take("case") { key = try expression() }
                else {
                    guard !seenDefault, take("default") else { throw Self.syntax }
                    seenDefault = true
                    key = nil
                }
                try expect(":")
                var body = [Stmt]()
                while token != "case" && token != "default" && token != "}" {
                    body += try statement(depth: depth + 1)
                }
                branches.append((key, body))
            }
            selections -= 1
            return [.selection(value, branches)]
        }
        let result: [Stmt]
        if take("return") {
            let empty = token == ";" || token == "}" || tokens[position].newLine
            result = [.result(empty ? nil : try expression())]
        } else if take("break") {
            guard selections > 0 || loops > 0 else { throw Self.syntax }
            result = [.stop]
        } else if take("continue") {
            guard loops > 0 else { throw Self.syntax }
            result = [.skip]
        } else if token == "var" || token == "let" || token == "const" {
            result = try declarations()
        } else {
            result = [.expression(try expression())]
        }
        try end()
        return result
    }

    private static let priority = [
        "=": 1, "+=": 1, "-=": 1, "*=": 1, "/=": 1,
        "?": 2, "||": 3, "&&": 4, "==": 5, "!=": 5,
        "<": 6, "<=": 6, ">": 6, ">=": 6, "+": 7, "-": 7, "*": 8, "/": 8, "%": 8
    ]
    private static let constructors: Set<String> = ["Vec2", "Vec3", "Vec4", "Date"]
    private static let methods: Set<String> = [
        "addSlider", "addText", "finish", "registerAudioBuffers", "getLayer", "play", "stop",
        "getHours", "getMinutes", "getSeconds", "getMilliseconds", "getDay", "getDate", "getMonth",
        "getFullYear", "getUTCMonth", "getUTCHours", "getUTCMinutes",
        "round", "floor", "abs", "min", "max", "sin", "cos", "sqrt", "acos", "pow", "random",
        "slice", "substring", "replace", "split", "splice", "join"
    ]

    private func writable(_ value: Expr) -> Bool {
        switch value {
        case .name: return true
        case .member(let base, _), .index(let base, _): return writable(base)
        default: return false
        }
    }

    private mutating func arguments(_ end: String, max: Int, depth: Int) throws -> [Expr] {
        var values = [Expr]()
        while !take(end) {
            guard values.count < max else { throw Self.limit }
            values.append(try expression(depth: depth))
            if !take(",") {
                try expect(end)
                break
            }
        }
        return values
    }

    private mutating func primary(depth: Int) throws -> Expr {
        if let text = tokens[position].literal {
            position += 1
            return .text(text)
        }
        if take("(") {
            let value = try expression(depth: depth)
            try expect(")")
            return value
        }
        if take("[") { return .list(try arguments("]", max: 128, depth: depth)) }
        if take("{") {
            var object = [String: Expr]()
            while !take("}") {
                let name = try identifier()
                guard object.count < 32, object[name] == nil else { throw Self.syntax }
                try expect(":")
                object[name] = try expression(depth: depth)
                if !take(",") {
                    try expect("}")
                    break
                }
            }
            return .object(object)
        }
        if take("true") { return .boolean(true) }
        if take("false") { return .boolean(false) }
        if take("undefined") { return .missing }
        if take("new") {
            let name = try identifier()
            guard Self.constructors.contains(name) else { throw Self.syntax }
            let args = take("(") ? try arguments(")", max: 4, depth: depth) : []
            return .call(.name(name), args)
        }
        if let number = Double(token), number.isFinite {
            position += 1
            return .number(number)
        }
        let name = try identifier()
        if name == "shared" {
            // The linker must know every cross-binding field before the
            // first frame. A static field may itself contain an indexed list.
            try expect(".")
            let field = try identifier()
            sharedNames.insert(field)
            return .member(.name(name), field)
        }
        return .name(name)
    }

    private mutating func expression(minimum: Int = 1, depth: Int = 0) throws -> Expr {
        if depth == 0 { nodes = 0 }
        guard depth < 32 else { throw Self.limit }
        var left: Expr
        if token == "!" || token == "-" || token == "+" {
            let op = token
            position += 1
            left = .unary(op, try expression(minimum: 9, depth: depth + 1))
        } else {
            left = try primary(depth: depth + 1)
        }
        while true {
            // Also limit non-recursive chains such as x.a.b.c... or x+x+x...
            nodes += 1
            guard nodes <= 256 else { throw Self.limit }
            if take(".") {
                left = .member(left, try identifier())
            } else if take("[") {
                left = .index(left, try expression(depth: depth + 1))
                try expect("]")
            } else if take("(") {
                switch left {
                case .name(let target):
                    if target != "createScriptProperties" && !Self.constructors.contains(target) {
                        calls[current, default: []].insert(target)
                    }
                case .member(_, let method) where Self.methods.contains(method): break
                default: throw Self.syntax
                }
                left = .call(left, try arguments(")", max: 12, depth: depth + 1))
            } else if (token == "++" || token == "--") && !tokens[position].newLine {
                guard writable(left) else { throw Self.syntax }
                left = .postfix(left, token)
                position += 1
            } else { break }
        }
        while let level = Self.priority[token], level >= minimum {
            let op = token
            position += 1
            if op == "?" {
                let yes = try expression(depth: depth + 1)
                try expect(":")
                left = .choice(left, yes, try expression(depth: depth + 1))
            } else if level == 1 {
                guard writable(left) else { throw Self.syntax }
                left = .assign(left, op, try expression(depth: depth + 1))
            } else {
                left = .binary(op, left, try expression(minimum: level + 1, depth: depth + 1))
            }
        }
        return left
    }
}
