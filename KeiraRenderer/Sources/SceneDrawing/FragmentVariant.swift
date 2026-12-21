// SPDX-License-Identifier: MIT

import Foundation

/// Some materials omit disabled flags that another pass for the same
/// fragment explicitly supplies. Validate those declarations as a set
/// before the graph can be drawn, independent of layer ordering.
final class FragmentCombinations {
    final class Flags {
        fileprivate var declared = Set<String>()
        fileprivate var omitted = Set<String>()
    }
    private var entries = [String: Flags]()

    func flags(for path: String) throws -> Flags {
        if let flags = entries[path] { return flags }
        guard entries.count < 256 else { throw SceneDrawingError.budget("fragment combinations") }
        let flags = Flags()
        entries[path] = flags
        return flags
    }

    func validate() throws {
        for flags in entries.values {
            if let key = flags.omitted.first(where: { !flags.declared.contains($0) }) {
                throw SceneDrawingError.unsupported("fragment condition symbol \(key)")
            }
        }
    }
}

/// Resolve the editor's numeric shader combinations before parsing arithmetic.
/// Symbols hold typed numbers only. There is no textual substitution, filesystem
/// access, include expansion or platform compiler in this step.
struct FragmentVariant {
    /// These names select built-in numeric operations. They are never
    /// resolved as paths, expanded as source, or passed to a compiler.
    enum Library: String {
        case vertex = "\"common_vertex.h\""
        case common = "\"common.h\""
        case fragment = "\"common_fragment.h\""
        case blending = "\"common_blending.h\""
    }

    private struct Branch {
        let parent: Bool
        var matched: Bool
        var hasElse = false
    }

    private(set) var source: String = ""
    private(set) var symbols: [String: Float] = [:]
    private(set) var aliases: [String: String] = [:]
    private(set) var defaults: Object = [:]
    private(set) var textures: [Int: String] = [:]
    private(set) var libraries = Set<Library>()

    init(_ raw: String, combos: Object, bound: Set<Int>, bindings: Bindings,
         siblings: FragmentCombinations.Flags? = nil, vertex: Bool = false) throws {
        guard raw.utf8.count <= 32_768, combos.count <= 32 else {
            throw SceneDrawingError.budget("fragment source or combinations")
        }
        for key in combos.keys {
            let value = try bindings.scalar(combos, key)
            guard Self.identifier(key), abs(value) <= 65_535, Int(exactly: value) != nil else {
                throw SceneDrawingError.invalid("fragment combination")
            }
            symbols[key] = Float(value)
            if let siblings, value == 0 || value == 1 {
                siblings.declared.insert(key)
                guard siblings.declared.count <= 32 else { throw SceneDrawingError.budget("fragment combinations") }
            }
        }
        var branch: [Branch] = []
        var active = true
        var comment = false
        var directives = 0
        var annotations = 0
        for line in raw.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let (code, note) = Self.split(line, comment: &comment)
            if code.first == "#" {
                directives += 1
                guard directives <= 128 else { throw SceneDrawingError.budget("fragment directives") }
                let statement = code.dropFirst().trimmingCharacters(in: .whitespaces)
                let name = String(statement.prefix(while: { $0.isLetter }))
                let argument = statement.dropFirst(name.count).trimmingCharacters(in: .whitespaces)
                guard !vertex || name == "include" else { throw SceneDrawingError.unsupported("vertex directive") }
                switch name {
                case "include":
                    guard let library = Library(rawValue: argument),
                          vertex ? library == .vertex : library != .vertex else {
                        throw SceneDrawingError.unsupported("fragment directive include")
                    }
                    guard active, branch.isEmpty, source.isEmpty, libraries.insert(library).inserted else {
                        throw SceneDrawingError.invalid("fragment import location or duplicate")
                    }
                case "if", "ifdef", "ifndef":
                    guard branch.count < 8 else { throw SceneDrawingError.budget("fragment conditional depth") }
                    let matched: Bool
                    if name == "if", let siblings, symbols[argument] == nil,
                       Self.identifier(argument), argument == argument.uppercased() {
                        // Only a bare flag can be omitted. It stays undefined
                        // for #ifdef, expressions and ordinary program symbols.
                        siblings.omitted.insert(argument)
                        guard siblings.omitted.count <= 32 else { throw SceneDrawingError.budget("fragment combinations") }
                        matched = false
                    } else if name == "if" {
                        matched = try Self.condition(argument, symbols: symbols)
                    } else {
                        guard Self.identifier(argument) else { throw SceneDrawingError.invalid("fragment condition") }
                        matched = (symbols[argument] != nil) == (name == "ifdef")
                    }
                    branch.append(Branch(parent: active, matched: matched))
                    active = active && matched
                case "elif", "else":
                    guard var current = branch.popLast(), !current.hasElse else {
                        throw SceneDrawingError.invalid("misplaced fragment alternative")
                    }
                    if name == "else" {
                        guard argument.isEmpty else { throw SceneDrawingError.invalid("fragment else") }
                        current.hasElse = true
                    }
                    let matched = try current.hasElse || Self.condition(argument, symbols: symbols)
                    active = current.parent && !current.matched && matched
                    current.matched = current.matched || matched
                    branch.append(current)
                case "endif":
                    guard let current = branch.popLast(), argument.isEmpty else {
                        throw SceneDrawingError.invalid("fragment endif")
                    }
                    active = current.parent
                case "define":
                    let fields = argument.split(whereSeparator: \.isWhitespace)
                    guard fields.count == 2, Self.identifier(String(fields[0])),
                          let value = Float(fields[1]), abs(value) <= 1_000_000 else {
                        throw SceneDrawingError.unsupported("non-numeric fragment definition")
                    }
                    if active {
                        let key = String(fields[0])
                        guard symbols[key] == nil else { throw SceneDrawingError.invalid("fragment redefinition") }
                        symbols[key] = value
                    }
                default:
                    throw SceneDrawingError.unsupported("fragment directive \(name.prefix(32))")
                }
                continue
            }
            guard active else { continue }
            if note.hasPrefix("[COMBO]") || (code.hasPrefix("uniform ") && note.first == "{") {
                annotations += 1
                guard annotations <= 64, note.utf8.count <= 4096 else {
                    throw SceneDrawingError.budget("fragment annotations")
                }
                try annotation(note, declaration: code, bound: bound)
            }
            if !code.isEmpty {
                guard code.utf8.allSatisfy({ $0 == 9 || (32...126).contains($0) }) else {
                    throw SceneDrawingError.invalid("fragment source character")
                }
                source += code + "\n"
            }
        }
        guard !comment && branch.isEmpty else { throw SceneDrawingError.invalid("unfinished fragment block") }
    }

    private static func split(_ line: Substring, comment: inout Bool) -> (String, String) {
        var code = "", note = ""
        var tail = line
        while !tail.isEmpty {
            if comment {
                if tail.hasPrefix("*/") {
                    comment = false
                    tail = tail.dropFirst(2)
                    code.append(" ")
                } else {
                    tail = tail.dropFirst()
                }
            } else if tail.hasPrefix("/*") {
                comment = true
                tail = tail.dropFirst(2)
            } else if tail.hasPrefix("//") {
                note = tail.dropFirst(2).trimmingCharacters(in: .whitespaces)
                break
            } else {
                code.append(tail.removeFirst())
            }
        }
        return (code.trimmingCharacters(in: .whitespaces), note)
    }

    static func identifier(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 64, name.first?.isNumber != true else { return false }
        return name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
    }

    private mutating func annotation(_ note: String, declaration: String, bound: Set<Int>) throws {
        let combo = note.hasPrefix("[COMBO]")
        let json = combo ? String(note.dropFirst(7)) : note
        guard let metadata = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? Object else {
            throw SceneDrawingError.invalid("fragment annotation")
        }
        if combo {
            guard let key = metadata["combo"] as? String, Self.identifier(key) else {
                throw SceneDrawingError.invalid("fragment combination name")
            }
            let value = try number(metadata["default"], field: key, default: 0)
            guard Int(exactly: value) != nil, abs(value) <= 65_535 else {
                throw SceneDrawingError.invalid("fragment combination default")
            }
            if symbols[key] == nil { symbols[key] = Float(value) }
            return
        }
        var tokens = declaration.split(whereSeparator: { $0.isWhitespace || $0 == ";" })
        if tokens.count == 4, ["lowp", "mediump", "highp"].contains(tokens[1]) { tokens.remove(at: 1) }
        guard tokens.count == 3, Self.identifier(String(tokens[2])) else {
            throw SceneDrawingError.invalid("uniform annotation")
        }
        let name = String(tokens[2])
        if tokens[1] == "sampler2D" {
            guard let index = (0..<4).first(where: { name == "g_Texture\($0)" }) else {
                throw SceneDrawingError.unsupported("uniform sampler")
            }
            if let path = metadata["default"] as? String, !path.isEmpty { textures[index] = path }
            if let key = metadata["combo"] as? String {
                guard Self.identifier(key) else { throw SceneDrawingError.invalid("sampler combination") }
                if symbols[key] == nil { symbols[key] = bound.contains(index) ? 1 : 0 }
            }
        } else {
            if let alias = metadata["material"] as? String {
                guard !alias.isEmpty, alias.utf8.count <= 256 else {
                    throw SceneDrawingError.invalid("material parameter alias")
                }
                aliases[name] = alias
            }
            if let value = metadata["default"] {
                guard value is NSNumber || value is String || value is [NSNumber] else {
                    throw SceneDrawingError.invalid("fragment uniform default")
                }
                defaults[name] = value
            }
        }
    }

    private static func condition(_ text: String, symbols: [String: Float]) throws -> Bool {
        guard !text.isEmpty, text.utf8.count <= 256 else { throw SceneDrawingError.invalid("fragment condition") }
        let pattern = #"[A-Za-z_]\w*|-?\d+|==|!=|>=|<=|&&|\|\||\S"#
        let re = try NSRegularExpression(pattern: pattern)
        let parts = re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range, in: text).map { String(text[$0]) }
        }
        guard parts.count <= 64 else { throw SceneDrawingError.budget("fragment condition tokens") }
        var index = 0
        func consume(_ token: String) -> Bool {
            guard index < parts.count, parts[index] == token else { return false }
            index += 1
            return true
        }
        func read(_ depth: Int) throws -> Float {
            guard depth < 12, index < parts.count else { throw SceneDrawingError.invalid("fragment condition") }
            if consume("!") { return try read(depth + 1) == 0 ? 1 : 0 }
            if consume("(") {
                let result = try disjunction(depth + 1)
                guard consume(")") else { throw SceneDrawingError.invalid("fragment condition parenthesis") }
                return result
            }
            if consume("defined") {
                let parentheses = consume("(")
                guard index < parts.count, identifier(parts[index]) else {
                    throw SceneDrawingError.invalid("fragment defined symbol")
                }
                let found = symbols[parts[index]] != nil
                index += 1
                guard !parentheses || consume(")") else { throw SceneDrawingError.invalid("fragment defined") }
                return found ? 1 : 0
            }
            let token = parts[index]
            index += 1
            if let value = symbols[token] { return value }
            if let value = Int(token), (-1_000_000...1_000_000).contains(value) { return Float(value) }
            throw SceneDrawingError.unsupported("fragment condition symbol \(token.prefix(64))")
        }
        // Parentheses around a numeric symbol preserve its value, e.g.
        // (MODE) == 2. Only a logical operation reduces a number to 0 or 1.
        func compare(_ depth: Int) throws -> Float {
            let a = try read(depth)
            if consume("==") { return try a == read(depth) ? 1 : 0 }
            if consume("!=") { return try a != read(depth) ? 1 : 0 }
            if consume(">=") { return try a >= read(depth) ? 1 : 0 }
            if consume("<=") { return try a <= read(depth) ? 1 : 0 }
            if consume(">") { return try a > read(depth) ? 1 : 0 }
            if consume("<") { return try a < read(depth) ? 1 : 0 }
            return a
        }
        func conjunction(_ depth: Int) throws -> Float {
            var result = try compare(depth)
            while consume("&&") { result = try compare(depth) != 0 && result != 0 ? 1 : 0 }
            return result
        }
        func disjunction(_ depth: Int) throws -> Float {
            var result = try conjunction(depth)
            while consume("||") { result = try conjunction(depth) != 0 || result != 0 ? 1 : 0 }
            return result
        }
        let result = try disjunction(0)
        guard index == parts.count else { throw SceneDrawingError.invalid("fragment condition remainder") }
        return result != 0
    }
}
