// SPDX-License-Identifier: MIT

import Foundation

/// One instance serves one property for one tick. The only persistent
/// storage is the explicitly staged variable table held by the caller.
final class OverlayEvaluator {
    typealias Value = OverlayValue
    typealias Expr = OverlayProgram.Expr
    typealias Stmt = OverlayProgram.Stmt
    private enum Flow { case next, stop, skip, result(Value) }

    let program: OverlayProgram
    let frame: OverlayFrame
    let exports: Set<String>
    var globals: [String: Value]
    private var locals = [String: Value]()
    private let overrides: Object
    private var depth = 0
    private var nodes = 0

    init(_ program: OverlayProgram, globals: [String: Value], overrides: Object,
         frame: OverlayFrame, exports: Set<String>) {
        self.program = program
        self.globals = globals
        self.overrides = overrides
        self.frame = frame
        self.exports = exports
    }

    func initialize() throws {
        _ = try run(program.globals)
    }

    func deliverMedia(_ media: SceneMediaState?, previous: SceneMediaState?, initial: Bool) throws {
        if initial || (media == nil) != (previous == nil) {
            _ = try invoke("mediaStatusChanged", [.event(["enabled": .bool(media != nil)])])
        }
        if previous?.playback != media?.playback {
            _ = try invoke("mediaPlaybackChanged", [.event(["state": .number(Double(media?.playback.rawValue ?? 0))])])
        }
        if previous?.properties != media?.properties {
            let fields = media?.properties ?? SceneMediaState.emptyProperties
            _ = try invoke("mediaPropertiesChanged", [.event(fields.mapValues(Value.text))])
        }
        // A stopped player has no timeline. Keep the controller's idle
        // defaults intact, including non-zero denominators in progress bars.
        guard let media, media.playback != .stopped, media.duration > 0 else { return }
        if previous?.duration != media.duration || previous?.position != media.position {
            _ = try invoke("mediaTimelineChanged", [.event(["duration": .number(media.duration),
                                                           "position": .number(media.position)])])
        }
    }

    func invoke(_ name: String, _ arguments: [Value] = []) throws -> Value {
        guard let function = program.functions[name] else { return .missing }
        guard depth < 8 else { throw SceneDrawingError.budget("SceneScript helper depth") }
        try frame.budget.enter()
        depth += 1
        let outer = locals
        locals = [:]
        defer {
            locals = outer
            depth -= 1
            frame.budget.leave()
        }
        for (i, key) in function.parameters.enumerated() {
            locals[key] = arguments.indices.contains(i) ? arguments[i] : .missing
        }
        if case let .result(value) = try run(function.body) { return value }
        return .missing
    }

    private func run(_ statements: [Stmt]) throws -> Flow {
        for statement in statements {
            try frame.budget.step()
            switch statement {
            case let .declare(key, expression):
                let value = try expression.map(eval) ?? .missing
                if depth == 0 { try store(key, value) }
                else { locals[key] = value }
            case let .expression(expression): _ = try eval(expression)
            case let .branch(condition, yes, no):
                let flow = try run(eval(condition).truth ? yes : no)
                if case .next = flow { continue }
                return flow
            case let .loop(start, test, increment, body):
                _ = try run(start)
                var count = 0
                while try test.map(eval)?.truth ?? true {
                    try frame.budget.step()
                    guard count < 128 else { throw SceneDrawingError.budget("SceneScript loop") }
                    count += 1
                    let flow = try run(body)
                    if case .stop = flow { break }
                    if case .result = flow { return flow }
                    if let increment { _ = try eval(increment) }
                }
            case let .selection(expression, branches):
                let pick = try eval(expression)
                var selected: Int?
                for (index, branch) in branches.enumerated() {
                    guard let key = branch.0 else { selected = index; continue }
                    if try pick.equal(to: eval(key), strict: true) { selected = index; break }
                }
                if let selected {
                    for (_, body) in branches[selected...] {
                        let flow = try run(body)
                        if case .stop = flow { break }
                        if case .next = flow { continue }
                        return flow
                    }
                }
            case let .result(expression): return .result(try expression.map(eval) ?? .missing)
            case .stop: return .stop
            case .skip: return .skip
            }
        }
        return .next
    }

    private func store(_ name: String, _ value: Value) throws {
        if depth > 0, locals[name] != nil {
            locals[name] = value
        } else {
            guard globals.count < 256 || globals[name] != nil else { throw SceneDrawingError.budget("controller variables") }
            globals[name] = value
        }
    }

    private func assign(_ target: Expr, _ value: Value) throws {
        switch target {
        case let .name(key): try store(key, value)
        case let .member(.name("shared"), key):
            if exports.contains(key) { frame.shared[key] = value }
            else { try store("." + key, value) }
        case let .member(base, key):
            guard case var .vector(v) = try eval(base), let i = Self.component(key) else {
                throw SceneDrawingError.unsupported("controller vector assignment")
            }
            v[i] = value.scalar
            try assign(base, .vector(v))
        case let .index(base, index):
            guard case var .list(a) = try eval(base),
                  let i = Int(exactly: try eval(index).scalar), (0..<128).contains(i) else {
                throw SceneDrawingError.budget("controller array index")
            }
            while a.count <= i { a.append(.missing) }
            a[i] = value
            try assign(base, .array(a))
        default: throw SceneDrawingError.unsupported("controller assignment")
        }
    }

    private static func component(_ name: String) -> Int? {
        switch name {
        case "x": 0
        case "y": 1
        case "z": 2
        case "w": 3
        default: nil
        }
    }

    private func member(_ base: Expr, _ name: String) throws -> Value {
        switch base {
        case .name("shared"): return exports.contains(name) ? (frame.shared[name] ?? .missing) : (globals["." + name] ?? .missing)
        case .name("scriptProperties"): return globals["@" + name] ?? .missing
        case .name("engine"):
            switch name {
            case "frametime": return .number(frame.delta)
            case "runtime": return .number(frame.time)
            case "screenResolution": return .vector(Vector(frame.size.width, frame.size.height, 0, 0))
            case "AUDIO_RESOLUTION_16": return .number(16)
            case "AUDIO_RESOLUTION_32": return .number(32)
            case "AUDIO_RESOLUTION_64": return .number(64)
            default: return .missing
            }
        case .name("input"):
            if name == "cursorLeftDown" { return .bool(frame.down) }
            guard name == "cursorScreenPosition" else { return .missing }
            let p = frame.cursor ?? CGPoint(x: 0.5, y: 0.5)
            return .vector(Vector(p.x * frame.size.width, p.y * frame.size.height, 0, 0))
        case .name("Math") where name == "PI": return .number(.pi)
        default: break
        }
        switch try eval(base) {
        case .event(let fields): return fields[name] ?? .missing
        case .vector(let v): return Self.component(name).map { .number(v[$0]) } ?? .missing
        case .text(let t) where name == "length": return .number(Double(t.utf16.count))
        case .list(let a) where name == "length": return .number(Double(a.count))
        case .audio(let n) where ["left", "right", "average"].contains(name): return .channel(name, n)
        default: return .missing
        }
    }

    private func eval(_ expr: Expr) throws -> Value {
        // Charge straight-line arithmetic in groups, as well as every
        // statement, loop iteration and helper. The budget is scene-wide.
        nodes += 1
        if nodes % 8 == 0 { try frame.budget.step() }
        switch expr {
        case let .number(n): return .number(n)
        case let .text(text): return .text(text)
        case let .boolean(b): return .bool(b)
        case .missing: return .missing
        case let .name(key): return locals[key] ?? globals[key] ?? .missing
        case let .list(array): return try .array(array.map(eval))
        case .object: throw SceneDrawingError.unsupported("controller object")
        case let .member(base, name): return try member(base, name)
        case let .index(base, index):
            let value = try eval(base)
            guard let i = Int(exactly: try eval(index).scalar) else { return .missing }
            switch value {
            case .list(let list) where list.indices.contains(i): return list[i]
            case .channel(let key, let n): return frame.audio(key, n, i)
            case .text(let t) where (0..<t.utf16.count).contains(i):
                return .text(String(decoding: t.utf16.dropFirst(i).prefix(1), as: UTF16.self))
            default: return .missing
            }
        case let .assign(target, op, right):
            let value: Value
            if op == "=" { value = try eval(right) }
            else { value = try eval(target).combine(String(op.dropLast()), eval(right)) }
            try assign(target, value)
            return value
        case let .postfix(target, op):
            let old = try eval(target)
            try assign(target, .number(old.scalar + (op == "++" ? 1 : -1)))
            return old
        case let .unary(op, operand):
            let v = try eval(operand)
            if op == "!" { return .bool(!v.truth) }
            return .number(op == "-" ? -v.scalar : v.scalar)
        case let .binary(op, left, right):
            let a = try eval(left)
            if op == "&&" { return try a.truth ? eval(right) : a }
            if op == "||" { return try a.truth ? a : eval(right) }
            return try a.combine(op, eval(right))
        case let .choice(condition, yes, no): return try eval(eval(condition).truth ? yes : no)
        case let .call(target, args): return try call(target, args)
        }
    }

    private func call(_ target: Expr, _ expressions: [Expr]) throws -> Value {
        if case let .member(base, method) = target, method == "addSlider" || method == "addText" {
            guard case .controls = try eval(base), expressions.count == 1,
                  case let .object(fields) = expressions[0], case let .text(key)? = fields["name"],
                  let raw = fields["value"] else { throw SceneDrawingError.invalid("controller control") }
            guard globals["@" + key] == nil, globals.keys.lazy.filter({ $0.first == "@" }).count < 32 else {
                throw SceneDrawingError.budget("controller controls")
            }
            let value = try eval(raw)
            let override = overrides[key]
            if method == "addText" {
                try store("@" + key, .label(override as? String ?? value.string))
            } else {
                let initial = try number(override, field: "slider", default: value.scalar)
                let low = try fields["min"].map(eval)?.scalar ?? -1e9
                let high = try fields["max"].map(eval)?.scalar ?? 1e9
                guard initial.isFinite, low.isFinite, high.isFinite, low <= high else {
                    throw SceneDrawingError.invalid("controller slider")
                }
                let v = initial.clamped(to: low...high)
                try store("@" + key, .number(try fields["integer"].map(eval)?.truth == true ? v.rounded() : v))
            }
            return .controls
        }
        let args = try expressions.map(eval)
        switch target {
        case .name("createScriptProperties"): return .controls
        case .name("Date"): return try frame.calendarDate(args)
        case .name("Vec2"), .name("Vec3"), .name("Vec4"):
            var v = Vector(repeating: args.count == 1 ? (args.first?.scalar ?? 0) : 0)
            for i in args.indices.prefix(4) { v[i] = args[i].scalar }
            return .vector(v)
        case .name(let name): return try invoke(name, args)
        case .member(.name("Math"), let name): return try frame.math(name, args)
        case .member(.name("engine"), "registerAudioBuffers"):
            guard let n = args.first?.scalar, [16.0, 32, 64].contains(n) else {
                throw SceneDrawingError.invalid("controller spectrum")
            }
            return .audio(Int(n))
        case .member(.name("thisScene"), "getLayer"):
            guard case .text(let name)? = args.first else { throw SceneDrawingError.invalid("controller sound") }
            return .sound(name)
        case let .member(base, method):
            let value = try eval(base)
            switch (value, method) {
            case (.controls, "finish"): return .controls
            case let (.date(d), key): return try frame.component(key, d)
            case let (.sound(name), action) where action == "play" || action == "stop":
                guard frame.sounds.count < 16 || frame.sounds[name] != nil else {
                    throw SceneDrawingError.budget("controller sounds")
                }
                frame.sounds[name] = action == "play"
                return .missing
            case (.text(let text), "replace") where args.count == 2 &&
                    args[0].string == #"/[\u{0080}-\u{FFFF}]/gu"# && args[1].string == "*":
                // This literal filter operates on Unicode scalars, never a
                // regular expression supplied by the wallpaper.
                var result = ""
                for scalar in text.unicodeScalars {
                    result.unicodeScalars.append((128...65535).contains(scalar.value) ? "*" : scalar)
                }
                return try .label(result)
            case (.text, "slice"), (.text, "substring"): return try value.segment(args, relative: method == "slice")
            case (.text(let text), "split") where args.count == 1 && !args[0].string.isEmpty:
                return try .array(text.components(separatedBy: args[0].string).map { .text($0) })
            case (.list(let elements), "join"):
                guard (args.first?.string.utf8.count ?? 0) <= 32 else { throw SceneDrawingError.budget("join separator") }
                return try .label(elements.map(\.string).joined(separator: args.first?.string ?? ","))
            case (.list(var a), "splice") where args.count == 2:
                guard let i = Int(exactly: args[0].scalar), (0...a.count).contains(i),
                      let count = Int(exactly: args[1].scalar), (0...128).contains(count) else {
                    throw SceneDrawingError.invalid("controller splice")
                }
                let range = i..<min(a.count, i + count)
                let removed = Array(a[range])
                a.removeSubrange(range)
                try assign(base, .list(a))
                return .list(removed)
            default: break
            }
        default: break
        }
        throw SceneDrawingError.unsupported("controller method")
    }
}
