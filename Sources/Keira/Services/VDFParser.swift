import Foundation

public enum VDFValue: Equatable, Sendable {
    case string(String)
    case object([String: VDFValue])

    public var stringValue: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }

    public var objectValue: [String: VDFValue]? {
        guard case .object(let value) = self else { return nil }
        return value
    }

    public subscript(key: String) -> VDFValue? {
        objectValue?[key]
    }
}

public enum VDFParserError: Error, Equatable, LocalizedError, Sendable {
    case unexpectedToken(position: Int, expected: String)
    case unexpectedEndOfInput(expected: String)
    case unterminatedQuotedString(position: Int)
    case unterminatedBlockComment(position: Int)

    public var errorDescription: String? {
        switch self {
        case .unexpectedToken(let position, let expected):
            "Unexpected VDF token at character \(position); expected \(expected)"
        case .unexpectedEndOfInput(let expected):
            "Unexpected end of VDF input; expected \(expected)"
        case .unterminatedQuotedString(let position):
            "Unterminated VDF string beginning at character \(position)"
        case .unterminatedBlockComment(let position):
            "Unterminated VDF comment beginning at character \(position)"
        }
    }
}

/// A small Valve KeyValues 1 parser sufficient for Steam's `libraryfolders.vdf` format.
public struct VDFParser: Sendable {
    public init() {}

    public func parse(_ source: String) throws -> VDFValue {
        var parser = Parser(source: source)
        return try parser.parseDocument()
    }
}

private extension VDFParser {
    enum TokenKind: Equatable {
        case text(String)
        case leftBrace
        case rightBrace
    }

    struct Token: Equatable {
        let kind: TokenKind
        let position: Int
    }

    struct Lexer {
        private let characters: [Character]
        private(set) var index = 0

        init(source: String) {
            characters = Array(source)
        }

        mutating func nextToken() throws -> Token? {
            try skipWhitespaceAndComments()
            guard let character = current else { return nil }
            let start = index

            switch character {
            case "{":
                index += 1
                return Token(kind: .leftBrace, position: start)
            case "}":
                index += 1
                return Token(kind: .rightBrace, position: start)
            case "\"":
                return Token(kind: .text(try readQuotedString()), position: start)
            default:
                return Token(kind: .text(readBareToken()), position: start)
            }
        }

        private var current: Character? {
            index < characters.count ? characters[index] : nil
        }

        private func peekCharacter(after offset: Int = 1) -> Character? {
            let target = index + offset
            return target < characters.count ? characters[target] : nil
        }

        private mutating func skipWhitespaceAndComments() throws {
            while let character = current {
                if character.isWhitespace {
                    index += 1
                    continue
                }

                if character == "/", peekCharacter(after: 1) == "/" {
                    index += 2
                    while let current, current != "\n", current != "\r" {
                        index += 1
                    }
                    continue
                }

                if character == "/", peekCharacter(after: 1) == "*" {
                    let start = index
                    index += 2
                    while index < characters.count {
                        if current == "*", peekCharacter(after: 1) == "/" {
                            index += 2
                            break
                        }
                        index += 1
                    }
                    if index >= characters.count,
                       !(characters.count >= 2
                         && characters[characters.count - 2] == "*"
                         && characters[characters.count - 1] == "/") {
                        throw VDFParserError.unterminatedBlockComment(position: start)
                    }
                    continue
                }

                return
            }
        }

        private mutating func readQuotedString() throws -> String {
            let start = index
            index += 1
            var result = ""

            while let character = current {
                index += 1
                if character == "\"" {
                    return result
                }

                guard character == "\\" else {
                    result.append(character)
                    continue
                }

                guard let escaped = current else {
                    throw VDFParserError.unterminatedQuotedString(position: start)
                }
                index += 1
                switch escaped {
                case "\"": result.append("\"")
                case "\\": result.append("\\")
                case "n": result.append("\n")
                case "r": result.append("\r")
                case "t": result.append("\t")
                default:
                    // KeyValues files in the wild sometimes contain unescaped Windows paths.
                    result.append("\\")
                    result.append(escaped)
                }
            }

            throw VDFParserError.unterminatedQuotedString(position: start)
        }

        private mutating func readBareToken() -> String {
            var result = ""
            while let character = current {
                if character.isWhitespace || character == "{" || character == "}" {
                    break
                }
                if character == "/",
                   peekCharacter(after: 1) == "/" || peekCharacter(after: 1) == "*" {
                    break
                }
                result.append(character)
                index += 1
            }
            return result
        }
    }

    struct Parser {
        private var lexer: Lexer
        private var lookahead: Token?
        private var reachedEnd = false

        init(source: String) {
            lexer = Lexer(source: source)
        }

        mutating func parseDocument() throws -> VDFValue {
            if case .leftBrace? = try peek()?.kind {
                _ = try take()
                let object = try parseObject(requiresClosingBrace: true)
                if let trailing = try peek() {
                    throw VDFParserError.unexpectedToken(
                        position: trailing.position,
                        expected: "end of input"
                    )
                }
                return .object(object)
            }

            return .object(try parseObject(requiresClosingBrace: false))
        }

        private mutating func parseObject(
            requiresClosingBrace: Bool
        ) throws -> [String: VDFValue] {
            var result: [String: VDFValue] = [:]

            while let keyToken = try peek() {
                if case .rightBrace = keyToken.kind {
                    guard requiresClosingBrace else {
                        throw VDFParserError.unexpectedToken(
                            position: keyToken.position,
                            expected: "a key"
                        )
                    }
                    _ = try take()
                    return result
                }

                guard case .text(let key) = keyToken.kind else {
                    throw VDFParserError.unexpectedToken(
                        position: keyToken.position,
                        expected: "a key"
                    )
                }
                _ = try take()

                guard let valueToken = try take() else {
                    throw VDFParserError.unexpectedEndOfInput(expected: "a value for \(key)")
                }

                switch valueToken.kind {
                case .text(let value):
                    result[key] = .string(value)
                case .leftBrace:
                    result[key] = .object(try parseObject(requiresClosingBrace: true))
                case .rightBrace:
                    throw VDFParserError.unexpectedToken(
                        position: valueToken.position,
                        expected: "a value for \(key)"
                    )
                }
            }

            if requiresClosingBrace {
                throw VDFParserError.unexpectedEndOfInput(expected: "}")
            }
            return result
        }

        private mutating func peek() throws -> Token? {
            if lookahead == nil, !reachedEnd {
                lookahead = try lexer.nextToken()
                reachedEnd = lookahead == nil
            }
            return lookahead
        }

        private mutating func take() throws -> Token? {
            let token = try peek()
            lookahead = nil
            return token
        }
    }
}
