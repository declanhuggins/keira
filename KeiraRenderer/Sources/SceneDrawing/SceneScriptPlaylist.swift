// SPDX-License-Identifier: MIT

import Foundation

enum ScriptPlaylist {
    typealias Statement = SceneScriptProgram.Statement
    typealias Expression = SceneScriptProgram.Expression
    typealias Value = ScriptValue

    /// A settings module that supplies shared thumbnail colors is needed
    /// before any effect's applyUserProperties handler samples that palette.
    static func suppliesPalette(_ program: SceneScriptProgram) -> Bool {
        let handlers = program.handlers
        guard handlers[.applyUserProperties] != nil, let event = handlers[.mediaThumbnailChanged],
              let argument = event.parameters.first, handlers.keys.allSatisfy({
                  $0 == .initialize || $0 == .applyUserProperties || $0 == .mediaThumbnailChanged
              }) else { return false }
        func publishesColor(_ statements: [Statement]) -> Bool {
            statements.contains {
                switch $0 {
                case .assign("shared", _?, "=", .member(.variable(let source), let field)):
                    return source == argument && SceneMediaState.thumbnailFields.contains(field)
                case .branch(_, let yes, let no): return publishesColor(yes) || publishesColor(no)
                default: return false
                }
            }
        }
        return publishesColor(event.body)
    }

    /// A cursor-only handler can share its switch with a controller.
    /// A script that computes a new visibility retains ownership.
    static func canSwitch(_ program: SceneScriptProgram) -> Bool {
        if program.layerCopies != nil, let update = program.handlers[.update] {
            return update.body.allSatisfy { statement in
                switch statement {
                case .forEach: return true
                case .branch(_, let yes, let no):
                    guard yes.count == 1, case .result(nil) = yes[0] else { return false }
                    return no.isEmpty
                default: return false
                }
            }
        }
        guard program.usesCursorEvents else { return false }
        guard let update = program.handlers[.update] else { return true }
        guard let input = update.parameters.first, update.body.count == 1,
              case .result(.variable(let output)) = update.body[0] else { return false }
        return input == output
    }

    static func filteredLayers(_ program: SceneScriptProgram) -> (contains: String, list: String)? {
        guard program.controlsCollection, let setup = program.handlers[.initialize]?.body else { return nil }
        for case .forEach(.call(.variable("thisScene")?, .enumerateLayers, _), _, let item, _, let body) in setup {
            guard body.statements.count == 1,
                  case .branch(.binary("&&", .call(.member(.variable(let layer), "name")?, .includes, let args),
                                       .member(.variable(let visible), "visible")), let selected, _) = body.statements[0],
                  item == layer, item == visible, args.count == 1, case .literal(.text(let text)) = args[0],
                  !text.isEmpty, case .appendNumber(let list, .variable(let target)) = selected.last,
                  target == item else { return nil }
            return (text, list)
        }
        return nil
    }

    /// Playlist media callbacks are limited to primitive metadata, local
    /// arithmetic, comparisons and calls to the program's validated helpers.
    static func acceptsMedia(_ body: [Statement], argument: String) -> Bool {
        func allowed(_ value: Expression) -> Bool {
            switch value {
            case .literal, .variable: return true
            case .member(.variable("shared"), _): return true
            case .member(.variable(let name), let key):
                return name == argument && ["title", "artist", "position", "duration", "state"].contains(key)
            case .unary(_, let x): return allowed(x)
            case .binary(_, let a, let b): return allowed(a) && allowed(b)
            case .conditional(let x, let a, let b): return allowed(x) && allowed(a) && allowed(b)
            default: return false
            }
        }
        return body.allSatisfy {
            switch $0 {
            case .assign(let name, let field, "=", let value):
                return (field == nil || name == "shared" || field == "title" || field == "artist") && allowed(value)
            case .result(nil): return true
            case .invoke(.helper(_, let args)): return args.allSatisfy(allowed)
            case .branch(let test, let yes, let no):
                return allowed(test) && acceptsMedia(yes, argument: argument) && acceptsMedia(no, argument: argument)
            default: return false
            }
        }
    }

    static func wrapWidth(_ pattern: String) -> Int? {
        let tail = #"}(\s|$)"#
        guard pattern.hasPrefix(".{1,"), pattern.hasSuffix(tail), let width = Int(pattern.dropFirst(4).dropLast(tail.count)),
              (1...100).contains(width) else { return nil }
        return width
    }

    // One fixed global match operation. No arbitrary regular expression
    // compiler or execution of user-provided patterns is involved.
    static func wrap(_ text: String, pattern: String, budget: ScriptBudget) throws -> Value {
        guard let width = wrapWidth(pattern) else { throw Value.invalid }
        let units = Array(text.utf16)
        var offset = 0, words = [String]()
        while offset < units.count {
            try budget.step()
            let end = min(units.count, offset + width)
            var last = end
            if last != units.count {
                while last > offset && ![9, 10, 13, 32].contains(units[last]) { last -= 1 }
                if last == offset { offset += 1; continue }
                last += 1
            }
            guard words.count < 128 else { throw SceneDrawingError.budget("SceneScript text lines") }
            words.append(String(decoding: units[offset..<last], as: UTF16.self))
            offset = last
        }
        return .labels(words)
    }
}

final class ScriptControllerFrame {
    var requests = [String]()
    var previousCaption = [Int: String]()
    var caption = [Int: String]()
    var visibility = [Int: Bool]()
    var opacity = [Int: Double]()
}
